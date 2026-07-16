package http2parse

import (
	"bytes"
	"encoding/binary"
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

func buildFrame(streamID uint32, typ, flags uint8, payload []byte) []byte {
	frame := make([]byte, frameHeaderLen+len(payload))
	frame[0] = byte(len(payload) >> 16)
	frame[1] = byte(len(payload) >> 8)
	frame[2] = byte(len(payload))
	frame[3] = typ
	frame[4] = flags
	binary.BigEndian.PutUint32(frame[5:9], streamID&0x7fffffff)
	copy(frame[frameHeaderLen:], payload)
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

func TestStreamParserReassemblesSplitPrefaceAndFrame(t *testing.T) {
	wire := append(append([]byte(nil), http2Preface...), buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":method", Value: "POST"},
		{Name: ":path", Value: "/pkg.Service/Split"},
		{Name: "content-type", Value: "application/grpc"},
	})...)
	parser := NewStreamParser()

	var results []Result
	sawPreface := false
	for _, b := range wire {
		parsed, started := parser.Feed([]byte{b}, false)
		sawPreface = sawPreface || started
		results = append(results, parsed...)
	}
	if !sawPreface {
		t.Fatal("split connection preface was not reported")
	}
	if len(results) != 1 || results[0].Path != "/pkg.Service/Split" || results[0].StreamID != 1 {
		t.Fatalf("split parse results = %+v", results)
	}
}

func TestStreamParserReassemblesContinuation(t *testing.T) {
	var encoded bytes.Buffer
	encoder := hpack.NewEncoder(&encoded)
	_ = encoder.WriteField(hpack.HeaderField{Name: ":method", Value: "POST"})
	_ = encoder.WriteField(hpack.HeaderField{Name: ":path", Value: "/pkg.Service/Continuation"})
	_ = encoder.WriteField(hpack.HeaderField{Name: "content-type", Value: "application/grpc"})
	block := encoded.Bytes()
	split := len(block) / 2
	wire := append(
		buildFrame(3, frameTypeHeaders, 0, block[:split]),
		buildFrame(3, frameTypeContinuation, flagEndHeaders, block[split:])...,
	)

	results, _ := NewStreamParser().Feed(wire, false)
	if len(results) != 1 || results[0].Path != "/pkg.Service/Continuation" || results[0].StreamID != 3 {
		t.Fatalf("continuation results = %+v", results)
	}
}

func TestStreamParserDropsTruncatedCaptureAndRecovers(t *testing.T) {
	parser := NewStreamParser()
	partial := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{{Name: ":path", Value: "/pkg.Service/Lost"}})
	if results, _ := parser.Feed(partial[:5], false); len(results) != 0 {
		t.Fatalf("partial results = %+v", results)
	}
	if results, _ := parser.Feed(partial[5:], true); len(results) != 0 {
		t.Fatalf("truncated results = %+v", results)
	}

	complete := buildHeadersFrame(3, flagEndHeaders, []hpack.HeaderField{{Name: ":path", Value: "/pkg.Service/Recovered"}})
	results, _ := parser.Feed(complete, false)
	if len(results) != 1 || results[0].Path != "/pkg.Service/Recovered" {
		t.Fatalf("recovery results = %+v", results)
	}
}

func TestStreamParserRejectsOversizedFrame(t *testing.T) {
	parser := NewStreamParser()
	header := make([]byte, frameHeaderLen)
	length := maxFramePayloadBytes + 1
	header[0] = byte(length >> 16)
	header[1] = byte(length >> 8)
	header[2] = byte(length)
	header[3] = frameTypeHeaders
	header[4] = flagEndHeaders

	if results, _ := parser.Feed(header, false); len(results) != 0 {
		t.Fatalf("oversized results = %+v", results)
	}
	complete := buildHeadersFrame(5, flagEndHeaders, []hpack.HeaderField{{Name: ":path", Value: "/pkg.Service/AfterOversize"}})
	results, _ := parser.Feed(complete, false)
	if len(results) != 1 || results[0].Path != "/pkg.Service/AfterOversize" {
		t.Fatalf("post-oversize results = %+v", results)
	}
}
