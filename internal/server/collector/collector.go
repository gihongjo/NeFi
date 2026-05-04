// Package collector는 nefi-agent로부터 이벤트를 수신하는 gRPC 서비스를 구현한다.
//
// 역할:
//
//	NefiCollector.SendEvents: agent가 클라이언트 스트리밍으로 TraceEvent를 push하면
//	HTTP 요청/응답을 연결(fd)단위로 추적해 메타데이터를 보강한 뒤 Store에 저장한다.
//
// HTTP 연결 추적:
//
//	요청 이벤트(method/path 있음, status 없음) → connTracker에 {pod, pid, fd} → {method, path} 저장
//	응답 이벤트(status 있음, method 없음)      → connTracker에서 꺼내 method/path 채움
//	이를 통해 응답 이벤트에도 엔드포인트 정보가 기록된다.
package collector

import (
	"io"
	"log"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/server/connstore"
	"github.com/gihongjo/nefi/internal/server/httpparse"
	"github.com/gihongjo/nefi/internal/server/store"
	"golang.org/x/net/http2/hpack"
	"google.golang.org/grpc/peer"
)

// Service는 NefiCollectorServer 인터페이스를 구현한다.
type Service struct {
	nefiv1.UnimplementedNefiCollectorServer
	store     store.Store
	connStore *connstore.Store
	tracker   *connTracker
}

// New는 주어진 Store를 사용하는 CollectorService를 반환한다.
func New(s store.Store, cs *connstore.Store) *Service {
	return &Service{
		store:     s,
		connStore: cs,
		tracker:   newConnTracker(),
	}
}

// SendEvents는 agent의 이벤트 스트림을 수신한다.
func (s *Service) SendEvents(stream nefiv1.NefiCollector_SendEventsServer) error {
	addr := ""
	if p, ok := peer.FromContext(stream.Context()); ok {
		addr = p.Addr.String()
	}
	log.Printf("[collector] agent connected: %s", addr)

	var received uint64
	for {
		event, err := stream.Recv()
		if err == io.EOF {
			break
		}
		if err != nil {
			log.Printf("[collector] stream error from %s: %v", addr, err)
			return err
		}
		if event.IsConnHint && s.connStore != nil {
			s.connStore.AddHint(event)
			received++
			continue
		}
		s.enrichHTTP(event)
		s.enrichGRPCHeader(event)
		s.store.Add(event)
		received++
	}

	log.Printf("[collector] agent %s disconnected — received %d events", addr, received)
	return stream.SendAndClose(&nefiv1.CollectSummary{Received: received})
}

// enrichGRPCHeader는 Protocol=14 (Go gRPC uprobe) 이벤트를 처리한다.
//
// BPF가 msg에 "name\0value\0" 형식으로 헤더 하나를 담아 보낸다.
//   - name=":path"       → grpcHdrCache에 저장, GrpcStatus=-1(요청)
//   - name="grpc-status" → 캐시에서 path를 꺼내 GrpcPath/GrpcStatus/LatencyNs 설정
//
// fd 필드에는 stream_id가 담겨 있다 (BPF에서 fd를 stream_id로 재사용).
func (s *Service) enrichGRPCHeader(event *nefiv1.TraceEvent) {
	if event.Protocol != 14 { // ProtoGRPCHeader
		return
	}
	if len(event.Payload) == 0 {
		return
	}

	name, value := parseGRPCHeaderMsg(event.Payload)
	if name == "" {
		return
	}

	streamID := event.Fd
	key := grpcHdrKey{PodName: event.PodName, PID: event.Pid, StreamID: streamID}

	switch name {
	case ":path":
		s.tracker.setGRPCHdr(key, value, event.TimestampNs)
		event.GrpcStreamId = streamID
		event.GrpcPath = value
		event.GrpcStatus = -1

	case "grpc-status":
		event.GrpcStreamId = streamID
		event.GrpcStatus = parseGRPCStatusStr(value)
		if path, reqTs, ok := s.tracker.popGRPCHdr(key); ok {
			event.GrpcPath = path
			if reqTs > 0 && event.TimestampNs >= reqTs {
				event.LatencyNs = event.TimestampNs - reqTs
			}
		}
	}
}

// parseGRPCHeaderMsg는 "name\0value\0..." 형식의 payload를 (name, value)로 파싱한다.
func parseGRPCHeaderMsg(payload []byte) (name, value string) {
	for i, b := range payload {
		if b == 0 {
			val := payload[i+1:]
			for len(val) > 0 && val[len(val)-1] == 0 {
				val = val[:len(val)-1]
			}
			return string(payload[:i]), string(val)
		}
	}
	return string(payload), ""
}

// parseGRPCStatusStr는 grpc-status 값 문자열을 int32로 변환한다.
func parseGRPCStatusStr(s string) int32 {
	var status int32
	for _, c := range s {
		if c < '0' || c > '9' {
			break
		}
		status = status*10 + int32(c-'0')
	}
	if status < 0 || status > 17 {
		return -1
	}
	return status
}

// enrichGRPC는 Protocol=2 (HTTP/2) 이벤트에서 gRPC 메타데이터를 파싱한다.
//
// HTTP/2 HEADERS 프레임 9바이트 헤더:
//
//	[0:3] length (big-endian 24-bit)
//	[3]   type   (0x01 = HEADERS)
//	[4]   flags  (0x01=END_STREAM, 0x04=END_HEADERS)
//	[5:9] stream ID (big-endian, 최상위 비트 제거)
//	[9:]  HPACK-encoded header block
//
// 요청 HEADERS (:path 있음):  GrpcPath/GrpcStreamId 설정, grpcHdrCache에 저장
// 응답 trailer (grpc-status): grpcHdrCache에서 path 복원, latency 계산
func (s *Service) enrichGRPC(event *nefiv1.TraceEvent) {
	if event.Protocol != 2 {
		return
	}
	if len(event.Payload) < 9 {
		return
	}

	frameType := event.Payload[3]
	if frameType != 0x01 { // HEADERS only
		return
	}

	frameLen := int(event.Payload[0])<<16 | int(event.Payload[1])<<8 | int(event.Payload[2])
	if len(event.Payload) < 9+frameLen {
		return
	}

	streamID := uint32(event.Payload[5])<<24 | uint32(event.Payload[6])<<16 |
		uint32(event.Payload[7])<<8 | uint32(event.Payload[8])
	streamID &= 0x7fffffff
	if streamID == 0 {
		return
	}

	dec := hpack.NewDecoder(4096, nil)
	fields, err := dec.DecodeFull(event.Payload[9 : 9+frameLen])
	if err != nil {
		return
	}

	var path, grpcStatusStr string
	for _, f := range fields {
		switch f.Name {
		case ":path":
			path = f.Value
		case "grpc-status":
			grpcStatusStr = f.Value
		}
	}

	key := grpcHdrKey{PodName: event.PodName, PID: event.Pid, StreamID: streamID}
	event.GrpcStreamId = streamID

	if grpcStatusStr != "" {
		// 응답 trailer
		event.GrpcStatus = parseGRPCStatusStr(grpcStatusStr)
		if cachedPath, reqTs, ok := s.tracker.popGRPCHdr(key); ok {
			event.GrpcPath = cachedPath
			if reqTs > 0 && event.TimestampNs >= reqTs {
				event.LatencyNs = event.TimestampNs - reqTs
			}
		}
	} else if path != "" {
		// 요청 HEADERS
		s.tracker.setGRPCHdr(key, path, event.TimestampNs)
		event.GrpcPath = path
		event.GrpcStatus = -1
	}
}

// enrichHTTP는 HTTP 이벤트의 payload를 파싱해 메타데이터 필드를 채운다.
//
// 요청 이벤트: method/path를 connTracker에 저장.
// 응답 이벤트: connTracker에서 같은 연결의 method/path를 꺼내 채움.
func (s *Service) enrichHTTP(event *nefiv1.TraceEvent) {
	if event.Protocol != 1 {
		return
	}
	parsed := httpparse.Parse(event.Payload)
	if parsed == nil {
		return
	}

	key := connKey{PodName: event.PodName, PID: event.Pid, FD: event.Fd}

	if parsed.Method != "" {
		// 요청 이벤트: 이후 응답과 매핑하기 위해 캐시에 저장
		s.tracker.set(key, parsed.Method, parsed.Path, event.TimestampNs)
		event.HttpMethod = parsed.Method
		event.HttpPath = parsed.Path
		event.HttpContentType = parsed.ContentType
		return
	}

	if parsed.StatusCode > 0 {
		// 응답 이벤트: 같은 연결의 요청 메타데이터를 꺼내 채움
		event.HttpStatus = parsed.StatusCode
		event.HttpContentType = parsed.ContentType
		if method, path, reqTs, ok := s.tracker.pop(key); ok {
			event.HttpMethod = method
			event.HttpPath = path
			if reqTs > 0 && event.TimestampNs >= reqTs {
				event.LatencyNs = event.TimestampNs - reqTs
			}
		}
	}
}
