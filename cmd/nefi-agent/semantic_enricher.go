//go:build linux

package main

import (
	"bytes"
	"time"

	agentgrpc "github.com/gihongjo/nefi/internal/agent/grpc"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/semantic/dnsparse"
	"github.com/gihongjo/nefi/internal/semantic/grpcparse"
	"github.com/gihongjo/nefi/internal/semantic/http2parse"
	"github.com/gihongjo/nefi/internal/semantic/httpparse"
	"golang.org/x/net/http2/hpack"
)

const (
	semanticCacheTTL        = 30 * time.Second
	semanticCleanupInterval = 10 * time.Second
)

var http2Preface = []byte("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")

type semanticConnKey struct {
	podName string
	pid     uint32
	fd      uint32
}

type semanticHTTPEntry struct {
	method    string
	path      string
	timestamp uint64
	expiresAt time.Time
}

type semanticGRPCKey struct {
	podName  string
	pid      uint32
	streamID uint32
}

type semanticGRPCEntry struct {
	path      string
	timestamp uint64
	expiresAt time.Time
}

type semanticDNSKey struct {
	podName    string
	pid        uint32
	fd         uint32
	id         uint16
	remoteIP   uint32
	remotePort uint16
}

type semanticDNSEntry struct {
	operation string
	resource  string
	timestamp uint64
	expiresAt time.Time
}

type semanticHpackEntry struct {
	decoder   *hpack.Decoder
	expiresAt time.Time
}

type semanticEnricher struct {
	httpCache     map[semanticConnKey]semanticHTTPEntry
	grpcCache     map[semanticGRPCKey]semanticGRPCEntry
	dnsCache      map[semanticDNSKey]semanticDNSEntry
	hpackDecoders map[semanticConnKey]semanticHpackEntry
	nextCleanup   time.Time
}

func newSemanticEnricher() *semanticEnricher {
	return &semanticEnricher{
		httpCache:     make(map[semanticConnKey]semanticHTTPEntry),
		grpcCache:     make(map[semanticGRPCKey]semanticGRPCEntry),
		dnsCache:      make(map[semanticDNSKey]semanticDNSEntry),
		hpackDecoders: make(map[semanticConnKey]semanticHpackEntry),
		nextCleanup:   time.Now().Add(semanticCleanupInterval),
	}
}

func (e *semanticEnricher) enrich(ev *model.DataEvent, podName string) agentgrpc.EventMetadata {
	if e == nil || ev == nil {
		return agentgrpc.EventMetadata{}
	}
	e.cleanupIfNeeded(time.Now())

	switch ev.Protocol {
	case model.ProtoHTTP:
		return e.enrichHTTP(ev, podName)
	case model.ProtoHTTP2:
		return e.enrichHTTP2(ev, podName)
	case model.ProtoGRPCHeader:
		return e.enrichGRPCHeader(ev, podName)
	case model.ProtoDNS:
		return e.enrichDNS(ev, podName)
	default:
		return agentgrpc.EventMetadata{}
	}
}

func (e *semanticEnricher) enrichHTTP(ev *model.DataEvent, podName string) agentgrpc.EventMetadata {
	parsed := httpparse.Parse(ev.Payload())
	if parsed == nil {
		return agentgrpc.EventMetadata{}
	}

	key := semanticConnKey{podName: podName, pid: ev.PID, fd: ev.FD}
	md := agentgrpc.EventMetadata{
		HTTPMethod:      parsed.Method,
		HTTPPath:        parsed.Path,
		HTTPStatus:      parsed.StatusCode,
		HTTPContentType: parsed.ContentType,
	}

	if parsed.Method != "" {
		e.httpCache[key] = semanticHTTPEntry{
			method:    parsed.Method,
			path:      parsed.Path,
			timestamp: ev.TimestampNs,
			expiresAt: time.Now().Add(semanticCacheTTL),
		}
		return md
	}

	if parsed.StatusCode > 0 {
		if entry, ok := e.httpCache[key]; ok {
			delete(e.httpCache, key)
			md.HTTPMethod = entry.method
			md.HTTPPath = entry.path
			if entry.timestamp > 0 && ev.TimestampNs >= entry.timestamp {
				md.LatencyNs = ev.TimestampNs - entry.timestamp
			}
		}
	}
	return md
}

func (e *semanticEnricher) enrichHTTP2(ev *model.DataEvent, podName string) agentgrpc.EventMetadata {
	payload := ev.Payload()
	if len(payload) == 0 {
		return agentgrpc.EventMetadata{}
	}

	conn := semanticConnKey{podName: podName, pid: ev.PID, fd: ev.FD}
	decoder := e.hpackDecoder(conn)
	if bytes.HasPrefix(payload, http2Preface) {
		decoder = e.resetHpackDecoder(conn)
	}

	results, _ := http2parse.Parse(payload, decoder)
	if len(results) == 0 {
		return agentgrpc.EventMetadata{}
	}

	var md agentgrpc.EventMetadata
	for _, result := range results {
		key := semanticGRPCKey{podName: podName, pid: ev.PID, streamID: result.StreamID}
		md.GRPCStreamID = result.StreamID

		if result.GRPCStatus >= 0 {
			md.GRPCStatus = result.GRPCStatus
			if entry, ok := e.popGRPC(key); ok {
				md.GRPCPath = entry.path
				if entry.timestamp > 0 && ev.TimestampNs >= entry.timestamp {
					md.LatencyNs = ev.TimestampNs - entry.timestamp
				}
			}
			continue
		}

		if result.Path != "" {
			e.setGRPC(key, result.Path, ev.TimestampNs)
			md.GRPCPath = result.Path
			md.GRPCStatus = grpcparse.StatusUnknown
		}
	}
	return md
}

func (e *semanticEnricher) enrichGRPCHeader(ev *model.DataEvent, podName string) agentgrpc.EventMetadata {
	name, value := grpcparse.ParseHeader(ev.Payload())
	if name == "" {
		return agentgrpc.EventMetadata{}
	}

	streamID := ev.FD
	key := semanticGRPCKey{podName: podName, pid: ev.PID, streamID: streamID}
	md := agentgrpc.EventMetadata{GRPCStreamID: streamID}

	switch name {
	case ":path":
		e.setGRPC(key, value, ev.TimestampNs)
		md.GRPCPath = value
		md.GRPCStatus = grpcparse.StatusUnknown
	case "grpc-status":
		md.GRPCStatus = grpcparse.ParseStatus(value)
		if entry, ok := e.popGRPC(key); ok {
			md.GRPCPath = entry.path
			if entry.timestamp > 0 && ev.TimestampNs >= entry.timestamp {
				md.LatencyNs = ev.TimestampNs - entry.timestamp
			}
		}
	}
	return md
}

func (e *semanticEnricher) enrichDNS(ev *model.DataEvent, podName string) agentgrpc.EventMetadata {
	parsed := dnsparse.Parse(ev.Payload())
	if parsed == nil {
		return agentgrpc.EventMetadata{}
	}

	operation := parsed.QTypeName
	if operation == "" {
		operation = "QUERY"
	}
	resource := parsed.QueryName
	if resource == "" {
		resource = "(unknown)"
	}
	md := agentgrpc.EventMetadata{
		SemanticProtocol:   model.SemanticProtocolDNS,
		SemanticOperation:  operation,
		SemanticResource:   resource,
		SemanticStatusCode: int32(parsed.RCode),
		SemanticStatus:     parsed.RCodeName,
		SemanticAttributes: dnsSemanticAttributes(parsed),
		SemanticTruncated:  parsed.Truncated,
	}

	key := semanticDNSKey{
		podName:    podName,
		pid:        ev.PID,
		fd:         ev.FD,
		id:         parsed.ID,
		remoteIP:   ev.RemoteIP,
		remotePort: ev.RemotePort,
	}
	if !parsed.IsResponse {
		e.dnsCache[key] = semanticDNSEntry{
			operation: operation,
			resource:  resource,
			timestamp: ev.TimestampNs,
			expiresAt: time.Now().Add(semanticCacheTTL),
		}
		return md
	}

	md.SemanticResult = model.SemanticResultSuccess
	if parsed.RCode != 0 {
		md.SemanticResult = model.SemanticResultError
	}
	if entry, ok := e.dnsCache[key]; ok {
		delete(e.dnsCache, key)
		if entry.operation != "" {
			md.SemanticOperation = entry.operation
		}
		if entry.resource != "" {
			md.SemanticResource = entry.resource
		}
		if entry.timestamp > 0 && ev.TimestampNs >= entry.timestamp {
			md.LatencyNs = ev.TimestampNs - entry.timestamp
		}
	}
	return md
}

func dnsSemanticAttributes(parsed *dnsparse.Message) map[string]string {
	attrs := make(map[string]string, 3)
	if parsed.QTypeName != "" {
		attrs["qtype"] = parsed.QTypeName
	}
	if parsed.RCodeName != "" {
		attrs["rcode"] = parsed.RCodeName
	}
	if parsed.Truncated {
		attrs["truncated"] = "true"
	}
	if len(attrs) == 0 {
		return nil
	}
	return attrs
}

func (e *semanticEnricher) setGRPC(key semanticGRPCKey, path string, ts uint64) {
	e.grpcCache[key] = semanticGRPCEntry{
		path:      path,
		timestamp: ts,
		expiresAt: time.Now().Add(semanticCacheTTL),
	}
}

func (e *semanticEnricher) popGRPC(key semanticGRPCKey) (semanticGRPCEntry, bool) {
	entry, ok := e.grpcCache[key]
	if !ok {
		return semanticGRPCEntry{}, false
	}
	delete(e.grpcCache, key)
	return entry, true
}

func (e *semanticEnricher) hpackDecoder(key semanticConnKey) *hpack.Decoder {
	entry, ok := e.hpackDecoders[key]
	if !ok {
		entry.decoder = hpack.NewDecoder(4096, nil)
	}
	entry.expiresAt = time.Now().Add(semanticCacheTTL)
	e.hpackDecoders[key] = entry
	return entry.decoder
}

func (e *semanticEnricher) resetHpackDecoder(key semanticConnKey) *hpack.Decoder {
	entry := semanticHpackEntry{
		decoder:   hpack.NewDecoder(4096, nil),
		expiresAt: time.Now().Add(semanticCacheTTL),
	}
	e.hpackDecoders[key] = entry
	return entry.decoder
}

func (e *semanticEnricher) cleanupIfNeeded(now time.Time) {
	if now.Before(e.nextCleanup) {
		return
	}
	for k, entry := range e.httpCache {
		if now.After(entry.expiresAt) {
			delete(e.httpCache, k)
		}
	}
	for k, entry := range e.grpcCache {
		if now.After(entry.expiresAt) {
			delete(e.grpcCache, k)
		}
	}
	for k, entry := range e.dnsCache {
		if now.After(entry.expiresAt) {
			delete(e.dnsCache, k)
		}
	}
	for k, entry := range e.hpackDecoders {
		if now.After(entry.expiresAt) {
			delete(e.hpackDecoders, k)
		}
	}
	e.nextCleanup = now.Add(semanticCleanupInterval)
}
