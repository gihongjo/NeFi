package collector

import (
	"sync"
	"time"

	"golang.org/x/net/http2/hpack"
)

const connTTL = 30 * time.Second

// connKey는 하나의 TCP 연결을 식별하는 키다.
// 동일 fd가 다른 연결에 재사용될 수 있으므로 PodName+PID+FD 조합을 사용한다.
type connKey struct {
	PodName string
	PID     uint32
	FD      uint32
}

type connEntry struct {
	method         string
	path           string
	reqTimestampNs uint64
	expiresAt      time.Time
}

// grpcHdrKey는 Go gRPC uprobe 이벤트(Protocol=14)의 상관관계 키다.
// fd 대신 stream_id를 사용한다.
type grpcHdrKey struct {
	PodName  string
	PID      uint32
	StreamID uint32
}

type grpcHdrEntry struct {
	path           string
	reqTimestampNs uint64
	expiresAt      time.Time
}

// grpcPeerKey는 원격 peer 정보가 없는 server-side gRPC 응답을 보강하기 위한 키다.
// HTTP/2 stream id는 연결 단위라 전역 유일하지 않으므로 server workload까지 포함한다.
type grpcPeerKey struct {
	ServerNs       string
	ServerWorkload string
	StreamID       uint32
}

type grpcPeerEntry struct {
	ClientNs       string
	ClientWorkload string
	ambiguous      bool
	expiresAt      time.Time
}

type hpackDecoderEntry struct {
	decoder   *hpack.Decoder
	expiresAt time.Time
}

// connTracker는 HTTP 및 gRPC 요청 메타데이터를 캐시해두고,
// 응답 이벤트가 오면 해당 요청의 메타데이터를 꺼내 쓸 수 있게 한다.
type connTracker struct {
	mu            sync.Mutex
	cache         map[connKey]connEntry       // HTTP/1.x
	grpcHdrCache  map[grpcHdrKey]grpcHdrEntry // Protocol=14 gRPC uprobe
	grpcPeerCache map[grpcPeerKey]grpcPeerEntry
	hpackDecoders map[connKey]hpackDecoderEntry
}

func newConnTracker() *connTracker {
	t := &connTracker{
		cache:         make(map[connKey]connEntry),
		grpcHdrCache:  make(map[grpcHdrKey]grpcHdrEntry),
		grpcPeerCache: make(map[grpcPeerKey]grpcPeerEntry),
		hpackDecoders: make(map[connKey]hpackDecoderEntry),
	}
	go t.cleanup()
	return t
}

// set은 요청 이벤트의 method/path/timestamp를 연결 키에 저장한다.
func (t *connTracker) set(key connKey, method, path string, reqTimestampNs uint64) {
	t.mu.Lock()
	t.cache[key] = connEntry{
		method:         method,
		path:           path,
		reqTimestampNs: reqTimestampNs,
		expiresAt:      time.Now().Add(connTTL),
	}
	t.mu.Unlock()
}

// pop은 연결 키에 저장된 method/path/timestamp를 꺼내고 캐시에서 제거한다.
func (t *connTracker) pop(key connKey) (method, path string, reqTimestampNs uint64, ok bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	e, exists := t.cache[key]
	if !exists {
		return "", "", 0, false
	}
	delete(t.cache, key)
	return e.method, e.path, e.reqTimestampNs, true
}

// setGRPCHdr는 Protocol=14 uprobe 이벤트에서 추출한 :path를 저장한다.
func (t *connTracker) setGRPCHdr(key grpcHdrKey, path string, reqTimestampNs uint64) {
	t.mu.Lock()
	t.grpcHdrCache[key] = grpcHdrEntry{
		path:           path,
		reqTimestampNs: reqTimestampNs,
		expiresAt:      time.Now().Add(connTTL),
	}
	t.mu.Unlock()
}

// popGRPCHdr는 grpcHdrCache에서 path와 타임스탬프를 꺼낸다.
// grpc-status 응답 이벤트 처리 시 path를 얻기 위해 호출한다.
func (t *connTracker) popGRPCHdr(key grpcHdrKey) (path string, reqTimestampNs uint64, ok bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	e, exists := t.grpcHdrCache[key]
	if !exists {
		return "", 0, false
	}
	delete(t.grpcHdrCache, key)
	return e.path, e.reqTimestampNs, true
}

func (t *connTracker) setGRPCPeer(key grpcPeerKey, clientNs, clientWorkload string) {
	if key.ServerNs == "" || key.ServerWorkload == "" || key.StreamID == 0 ||
		clientNs == "" || clientWorkload == "" {
		return
	}

	now := time.Now()
	t.mu.Lock()
	defer t.mu.Unlock()

	existing, ok := t.grpcPeerCache[key]
	if ok && now.Before(existing.expiresAt) {
		if existing.ambiguous ||
			existing.ClientNs != clientNs ||
			existing.ClientWorkload != clientWorkload {
			existing.ambiguous = true
			existing.expiresAt = now.Add(connTTL)
			t.grpcPeerCache[key] = existing
			return
		}
	}

	t.grpcPeerCache[key] = grpcPeerEntry{
		ClientNs:       clientNs,
		ClientWorkload: clientWorkload,
		expiresAt:      now.Add(connTTL),
	}
}

func (t *connTracker) getGRPCPeer(key grpcPeerKey) (clientNs, clientWorkload string, ok bool) {
	if key.ServerNs == "" || key.ServerWorkload == "" || key.StreamID == 0 {
		return "", "", false
	}

	t.mu.Lock()
	defer t.mu.Unlock()

	entry, exists := t.grpcPeerCache[key]
	if !exists {
		return "", "", false
	}
	if time.Now().After(entry.expiresAt) {
		delete(t.grpcPeerCache, key)
		return "", "", false
	}
	if entry.ambiguous || entry.ClientNs == "" || entry.ClientWorkload == "" {
		return "", "", false
	}
	return entry.ClientNs, entry.ClientWorkload, true
}

// hpackDecoder returns a connection-scoped HTTP/2 HPACK decoder. Real gRPC
// traffic commonly uses HPACK dynamic table references across frames, so a
// decoder per captured event is not sufficient.
func (t *connTracker) hpackDecoder(key connKey) *hpack.Decoder {
	t.mu.Lock()
	defer t.mu.Unlock()
	entry, ok := t.hpackDecoders[key]
	if !ok {
		entry.decoder = hpack.NewDecoder(4096, nil)
	}
	entry.expiresAt = time.Now().Add(connTTL)
	t.hpackDecoders[key] = entry
	return entry.decoder
}

func (t *connTracker) resetHpackDecoder(key connKey) *hpack.Decoder {
	t.mu.Lock()
	defer t.mu.Unlock()
	entry := hpackDecoderEntry{
		decoder:   hpack.NewDecoder(4096, nil),
		expiresAt: time.Now().Add(connTTL),
	}
	t.hpackDecoders[key] = entry
	return entry.decoder
}

// cleanup은 10초마다 만료된 항목을 제거한다.
func (t *connTracker) cleanup() {
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		now := time.Now()
		t.mu.Lock()
		for k, e := range t.cache {
			if now.After(e.expiresAt) {
				delete(t.cache, k)
			}
		}
		for k, e := range t.grpcHdrCache {
			if now.After(e.expiresAt) {
				delete(t.grpcHdrCache, k)
			}
		}
		for k, e := range t.grpcPeerCache {
			if now.After(e.expiresAt) {
				delete(t.grpcPeerCache, k)
			}
		}
		for k, e := range t.hpackDecoders {
			if now.After(e.expiresAt) {
				delete(t.hpackDecoders, k)
			}
		}
		t.mu.Unlock()
	}
}
