package http2parse

import (
	"bytes"
	"fmt"
	"strings"
	"testing"

	"golang.org/x/net/http2/hpack"
)

// buildHeadersFrame은 테스트용 HTTP/2 HEADERS 프레임을 생성한다.
func buildHeadersFrame(streamID uint32, flags uint8, headers []hpack.HeaderField) []byte {
	var buf bytes.Buffer
	enc := hpack.NewEncoder(&buf)
	for _, hf := range headers {
		enc.WriteField(hf)
	}
	block := buf.Bytes()

	length := len(block)
	frame := make([]byte, frameHeaderLen+length)
	frame[0] = byte(length >> 16)
	frame[1] = byte(length >> 8)
	frame[2] = byte(length)
	frame[3] = frameTypeHeaders
	frame[4] = flags
	frame[5] = byte(streamID >> 24)
	frame[6] = byte(streamID >> 16)
	frame[7] = byte(streamID >> 8)
	frame[8] = byte(streamID)
	copy(frame[frameHeaderLen:], block)
	return frame
}

func newDecoder() *hpack.Decoder {
	return hpack.NewDecoder(4096, nil)
}

func TestParse_GRPCRequest(t *testing.T) {
	payload := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":method", Value: "POST"},
		{Name: ":path", Value: "/helloworld.Greeter/SayHello?token=secret"},
		{Name: ":scheme", Value: "http"},
		{Name: "content-type", Value: "application/grpc"},
	})

	results, _ := Parse(payload, newDecoder())
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	r := results[0]
	if r.StreamID != 1 {
		t.Errorf("StreamID: got %d, want 1", r.StreamID)
	}
	if r.Path != "/helloworld.Greeter/SayHello" {
		t.Errorf("Path: got %q, want /helloworld.Greeter/SayHello", r.Path)
	}
	if !r.IsRequest {
		t.Error("IsRequest: want true")
	}
	if r.GRPCStatus != grpcStatusUnknown {
		t.Errorf("GRPCStatus: got %d, want %d", r.GRPCStatus, grpcStatusUnknown)
	}
}

func TestParse_GRPCRequestIgnoresSensitiveHeaders(t *testing.T) {
	payload := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":method", Value: "POST"},
		{Name: ":path", Value: "/pkg.Service/Call?token=secret-query"},
		{Name: "content-type", Value: "application/grpc"},
		{Name: "authorization", Value: "Bearer secret-token"},
		{Name: "cookie", Value: "session=secret-cookie"},
		{Name: "grpc-message", Value: "secret-message"},
	})

	results, _ := Parse(payload, newDecoder())
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	if results[0].Path != "/pkg.Service/Call" {
		t.Fatalf("Path = %q, want /pkg.Service/Call", results[0].Path)
	}
	for _, forbidden := range []string{"secret", "authorization", "cookie", "grpc-message"} {
		if strings.Contains(fmt.Sprintf("%+v", results[0]), forbidden) {
			t.Fatalf("result leaked %q: %+v", forbidden, results[0])
		}
	}
}

func TestParse_InvalidGRPCPathIgnored(t *testing.T) {
	payload := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "helloworld.Greeter/SayHello"},
	})

	results, _ := Parse(payload, newDecoder())
	if len(results) != 0 {
		t.Fatalf("invalid path produced %d result(s), want 0", len(results))
	}
}

func TestParse_GRPCTrailer(t *testing.T) {
	payload := buildHeadersFrame(1, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "0"},
		{Name: "grpc-message", Value: ""},
	})

	results, _ := Parse(payload, newDecoder())
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	r := results[0]
	if r.GRPCStatus != 0 {
		t.Errorf("GRPCStatus: got %d, want 0", r.GRPCStatus)
	}
	if !r.IsTrailer {
		t.Error("IsTrailer: want true")
	}
}

func TestParse_GRPCError(t *testing.T) {
	payload := buildHeadersFrame(3, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "14"}, // UNAVAILABLE
	})

	results, _ := Parse(payload, newDecoder())
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	if results[0].GRPCStatus != 14 {
		t.Errorf("GRPCStatus: got %d, want 14", results[0].GRPCStatus)
	}
}

func TestParse_InvalidGRPCStatusIgnored(t *testing.T) {
	for _, value := range []string{"", "ok", "0x", "17", "18"} {
		payload := buildHeadersFrame(3, flagEndStream|flagEndHeaders, []hpack.HeaderField{
			{Name: "grpc-status", Value: value},
		})

		results, _ := Parse(payload, newDecoder())
		if len(results) != 0 {
			t.Fatalf("grpc-status %q produced %d result(s), want 0", value, len(results))
		}
	}
}

func TestParse_MultipleFrames(t *testing.T) {
	decoder := newDecoder()
	f1 := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/svc.A/MethodA"},
	})
	f2 := buildHeadersFrame(3, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/svc.B/MethodB"},
	})
	results, _ := Parse(append(f1, f2...), decoder)
	if len(results) != 2 {
		t.Fatalf("expected 2 results, got %d", len(results))
	}
	if results[0].Path != "/svc.A/MethodA" {
		t.Errorf("first path: got %q", results[0].Path)
	}
	if results[1].Path != "/svc.B/MethodB" {
		t.Errorf("second path: got %q", results[1].Path)
	}
}

func TestParse_TruncatedFrame(t *testing.T) {
	payload := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/svc/Method"},
	})
	// 잘린 payload — 패닉 없이 종료되어야 함
	results, _ := Parse(payload[:len(payload)/2], newDecoder())
	_ = results
}
