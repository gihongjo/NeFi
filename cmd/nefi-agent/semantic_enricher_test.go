//go:build linux

package main

import (
	"bytes"
	"testing"

	"github.com/gihongjo/nefi/internal/model"
	"golang.org/x/net/http2/hpack"
)

func dataEventWithPayload(protocol model.Protocol, pid, fd uint32, ts uint64, payload []byte) *model.DataEvent {
	ev := &model.DataEvent{
		TimestampNs: ts,
		PID:         pid,
		FD:          fd,
		Protocol:    protocol,
		MsgSize:     uint32(len(payload)),
	}
	copy(ev.Msg[:], payload)
	return ev
}

func buildSemanticHeadersFrame(streamID uint32, flags uint8, headers []hpack.HeaderField) []byte {
	var buf bytes.Buffer
	enc := hpack.NewEncoder(&buf)
	for _, hf := range headers {
		_ = enc.WriteField(hf)
	}
	block := buf.Bytes()

	const frameHeaderLen = 9
	frame := make([]byte, frameHeaderLen+len(block))
	frame[0] = byte(len(block) >> 16)
	frame[1] = byte(len(block) >> 8)
	frame[2] = byte(len(block))
	frame[3] = 0x01
	frame[4] = flags
	frame[5] = byte(streamID >> 24)
	frame[6] = byte(streamID >> 16)
	frame[7] = byte(streamID >> 8)
	frame[8] = byte(streamID)
	copy(frame[frameHeaderLen:], block)
	return frame
}

func TestSemanticEnricherHTTPResponseLatency(t *testing.T) {
	enricher := newSemanticEnricher()

	req := dataEventWithPayload(
		model.ProtoHTTP,
		100,
		7,
		1_000_000,
		[]byte("GET /api/users HTTP/1.1\r\nHost: example.com\r\nContent-Type: application/json\r\n\r\n"),
	)
	reqMD := enricher.enrich(req, "client-abc12-def34")
	if reqMD.HTTPMethod != "GET" || reqMD.HTTPPath != "/api/users" {
		t.Fatalf("request metadata = method=%q path=%q", reqMD.HTTPMethod, reqMD.HTTPPath)
	}

	resp := dataEventWithPayload(
		model.ProtoHTTP,
		100,
		7,
		5_000_000,
		[]byte("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{}"),
	)
	respMD := enricher.enrich(resp, "client-abc12-def34")
	if respMD.HTTPStatus != 200 {
		t.Fatalf("HTTPStatus = %d, want 200", respMD.HTTPStatus)
	}
	if respMD.HTTPMethod != "GET" || respMD.HTTPPath != "/api/users" {
		t.Fatalf("response metadata = method=%q path=%q", respMD.HTTPMethod, respMD.HTTPPath)
	}
	if respMD.LatencyNs != 4_000_000 {
		t.Fatalf("LatencyNs = %d, want 4000000", respMD.LatencyNs)
	}
}

func TestSemanticEnricherGRPCHeaderResponseLatency(t *testing.T) {
	enricher := newSemanticEnricher()

	req := dataEventWithPayload(
		model.ProtoGRPCHeader,
		200,
		3,
		10_000,
		[]byte(":path\x00/grpcbin.GRPCBin/Empty\x00"),
	)
	reqMD := enricher.enrich(req, "grpcbin-abc12-def34")
	if reqMD.GRPCPath != "/grpcbin.GRPCBin/Empty" || reqMD.GRPCStatus != -1 || reqMD.GRPCStreamID != 3 {
		t.Fatalf("request metadata = path=%q status=%d stream=%d",
			reqMD.GRPCPath, reqMD.GRPCStatus, reqMD.GRPCStreamID)
	}

	resp := dataEventWithPayload(
		model.ProtoGRPCHeader,
		200,
		3,
		15_000,
		[]byte("grpc-status\x000\x00"),
	)
	respMD := enricher.enrich(resp, "grpcbin-abc12-def34")
	if respMD.GRPCPath != "/grpcbin.GRPCBin/Empty" || respMD.GRPCStatus != 0 || respMD.GRPCStreamID != 3 {
		t.Fatalf("response metadata = path=%q status=%d stream=%d",
			respMD.GRPCPath, respMD.GRPCStatus, respMD.GRPCStreamID)
	}
	if respMD.LatencyNs != 5_000 {
		t.Fatalf("LatencyNs = %d, want 5000", respMD.LatencyNs)
	}
}

func TestSemanticEnricherHTTP2GRPCResponseLatency(t *testing.T) {
	enricher := newSemanticEnricher()
	const flagEndStream = 0x01
	const flagEndHeaders = 0x04

	reqPayload := buildSemanticHeadersFrame(9, flagEndHeaders, []hpack.HeaderField{
		{Name: ":method", Value: "POST"},
		{Name: ":path", Value: "/pkg.Service/Call"},
		{Name: "content-type", Value: "application/grpc"},
	})
	req := dataEventWithPayload(model.ProtoHTTP2, 300, 11, 1_000, reqPayload)
	reqMD := enricher.enrich(req, "grpc-client-abc12-def34")
	if reqMD.GRPCPath != "/pkg.Service/Call" || reqMD.GRPCStatus != -1 || reqMD.GRPCStreamID != 9 {
		t.Fatalf("request metadata = path=%q status=%d stream=%d",
			reqMD.GRPCPath, reqMD.GRPCStatus, reqMD.GRPCStreamID)
	}

	respPayload := buildSemanticHeadersFrame(9, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "0"},
	})
	resp := dataEventWithPayload(model.ProtoHTTP2, 300, 11, 9_000, respPayload)
	respMD := enricher.enrich(resp, "grpc-client-abc12-def34")
	if respMD.GRPCPath != "/pkg.Service/Call" || respMD.GRPCStatus != 0 || respMD.GRPCStreamID != 9 {
		t.Fatalf("response metadata = path=%q status=%d stream=%d",
			respMD.GRPCPath, respMD.GRPCStatus, respMD.GRPCStreamID)
	}
	if respMD.LatencyNs != 8_000 {
		t.Fatalf("LatencyNs = %d, want 8000", respMD.LatencyNs)
	}
}
