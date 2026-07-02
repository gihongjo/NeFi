package collector

import (
	"bytes"
	"strings"
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/store"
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

	const frameHeaderLen = 9
	frame := make([]byte, frameHeaderLen+len(block))
	frame[0] = byte(len(block) >> 16)
	frame[1] = byte(len(block) >> 8)
	frame[2] = byte(len(block))
	frame[3] = 0x01 // HEADERS
	frame[4] = flags
	frame[5] = byte(streamID >> 24)
	frame[6] = byte(streamID >> 16)
	frame[7] = byte(streamID >> 8)
	frame[8] = byte(streamID)
	copy(frame[frameHeaderLen:], block)
	return frame
}

const (
	flagEndStream  = 0x01
	flagEndHeaders = 0x04
)

func newService() *Service {
	return &Service{tracker: newConnTracker()}
}

// TestEnrichGRPC_RequestSetsPath는 HEADERS 요청 프레임이 들어왔을 때
// event.GrpcPath와 GrpcStreamId가 설정되는지 검증한다.
func TestEnrichGRPC_RequestSetsPath(t *testing.T) {
	svc := newService()

	payload := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":method", Value: "POST"},
		{Name: ":path", Value: "/helloworld.Greeter/SayHello"},
		{Name: "content-type", Value: "application/grpc"},
	})
	ev := &nefiv1.TraceEvent{
		Protocol:    2,
		PodName:     "greeter-abc12-xyz01",
		Pid:         100,
		Fd:          5,
		TimestampNs: 1000,
		Payload:     payload,
	}

	svc.enrichGRPC(ev)

	if ev.GrpcPath != "/helloworld.Greeter/SayHello" {
		t.Errorf("GrpcPath: got %q, want /helloworld.Greeter/SayHello", ev.GrpcPath)
	}
	if ev.GrpcStreamId != 1 {
		t.Errorf("GrpcStreamId: got %d, want 1", ev.GrpcStreamId)
	}
	if ev.GrpcStatus != -1 {
		t.Errorf("GrpcStatus: got %d, want -1 (pending)", ev.GrpcStatus)
	}
}

// TestEnrichGRPC_TrailerSetsStatus는 trailer 프레임이 들어왔을 때
// 이전에 저장된 path가 복원되고 grpc-status가 설정되는지 검증한다.
func TestEnrichGRPC_TrailerSetsStatus(t *testing.T) {
	svc := newService()

	// 1) 요청 프레임 처리
	reqPayload := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/helloworld.Greeter/SayHello"},
	})
	evReq := &nefiv1.TraceEvent{
		Protocol:    2,
		PodName:     "greeter-abc12-xyz01",
		Pid:         100,
		Fd:          5,
		TimestampNs: 1_000_000,
		Payload:     reqPayload,
	}
	svc.enrichGRPC(evReq)

	// 2) trailer 프레임 처리 (같은 연결, 같은 streamID)
	trailerPayload := buildHeadersFrame(1, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "0"},
	})
	evResp := &nefiv1.TraceEvent{
		Protocol:    2,
		PodName:     "greeter-abc12-xyz01",
		Pid:         100,
		Fd:          5,
		TimestampNs: 5_000_000,
		Payload:     trailerPayload,
	}
	svc.enrichGRPC(evResp)

	if evResp.GrpcPath != "/helloworld.Greeter/SayHello" {
		t.Errorf("GrpcPath: got %q, want /helloworld.Greeter/SayHello", evResp.GrpcPath)
	}
	if evResp.GrpcStatus != 0 {
		t.Errorf("GrpcStatus: got %d, want 0 (OK)", evResp.GrpcStatus)
	}
	// latency = 5_000_000 - 1_000_000 = 4_000_000 ns
	if evResp.LatencyNs != 4_000_000 {
		t.Errorf("LatencyNs: got %d, want 4000000", evResp.LatencyNs)
	}
}

// TestEnrichGRPC_ErrorStatus는 grpc-status > 0 (에러)가 올바르게 기록되는지 검증한다.
func TestEnrichGRPC_ErrorStatus(t *testing.T) {
	svc := newService()

	reqPayload := buildHeadersFrame(3, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/pkg.Svc/Method"},
	})
	svc.enrichGRPC(&nefiv1.TraceEvent{
		Protocol: 2, PodName: "svc-aaa11-bbb22", Pid: 1, Fd: 2,
		TimestampNs: 1000, Payload: reqPayload,
	})

	trailerPayload := buildHeadersFrame(3, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "14"}, // UNAVAILABLE
	})
	evResp := &nefiv1.TraceEvent{
		Protocol: 2, PodName: "svc-aaa11-bbb22", Pid: 1, Fd: 2,
		TimestampNs: 2000, Payload: trailerPayload,
	}
	svc.enrichGRPC(evResp)

	if evResp.GrpcStatus != 14 {
		t.Errorf("GrpcStatus: got %d, want 14", evResp.GrpcStatus)
	}
}

// TestEnrichGRPC_NonHTTP2Skipped는 Protocol != 2인 이벤트를 건너뛰는지 검증한다.
func TestEnrichGRPC_NonHTTP2Skipped(t *testing.T) {
	svc := newService()

	ev := &nefiv1.TraceEvent{
		Protocol: 1, // HTTP/1.x
		PodName:  "pod-abc12-xyz01",
		GrpcPath: "", // enrichGRPC가 건드리지 않아야 함
	}
	svc.enrichGRPC(ev)

	if ev.GrpcPath != "" || ev.GrpcStatus != 0 {
		t.Error("enrichGRPC should not modify HTTP/1.x events")
	}
}

// TestEnrichGRPC_MultiStream은 같은 연결의 두 스트림이 독립적으로 추적되는지 검증한다.
func TestEnrichGRPC_MultiStream(t *testing.T) {
	svc := newService()

	// stream 1 요청
	req1 := buildHeadersFrame(1, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/svc.A/MethodA"},
	})
	// stream 3 요청
	req3 := buildHeadersFrame(3, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/svc.B/MethodB"},
	})

	svc.enrichGRPC(&nefiv1.TraceEvent{
		Protocol: 2, PodName: "pod-aaa11-bbb22", Pid: 10, Fd: 7,
		TimestampNs: 1000, Payload: req1,
	})
	svc.enrichGRPC(&nefiv1.TraceEvent{
		Protocol: 2, PodName: "pod-aaa11-bbb22", Pid: 10, Fd: 7,
		TimestampNs: 2000, Payload: req3,
	})

	// stream 1 trailer
	tr1 := buildHeadersFrame(1, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "0"},
	})
	evResp1 := &nefiv1.TraceEvent{
		Protocol: 2, PodName: "pod-aaa11-bbb22", Pid: 10, Fd: 7,
		TimestampNs: 3000, Payload: tr1,
	}
	svc.enrichGRPC(evResp1)

	if evResp1.GrpcPath != "/svc.A/MethodA" {
		t.Errorf("stream1 path: got %q, want /svc.A/MethodA", evResp1.GrpcPath)
	}

	// stream 3 trailer
	tr3 := buildHeadersFrame(3, flagEndStream|flagEndHeaders, []hpack.HeaderField{
		{Name: "grpc-status", Value: "2"},
	})
	evResp3 := &nefiv1.TraceEvent{
		Protocol: 2, PodName: "pod-aaa11-bbb22", Pid: 10, Fd: 7,
		TimestampNs: 4000, Payload: tr3,
	}
	svc.enrichGRPC(evResp3)

	if evResp3.GrpcPath != "/svc.B/MethodB" {
		t.Errorf("stream3 path: got %q, want /svc.B/MethodB", evResp3.GrpcPath)
	}
	if evResp3.GrpcStatus != 2 {
		t.Errorf("stream3 status: got %d, want 2", evResp3.GrpcStatus)
	}
}

func TestEnrichGRPCPeer_ServerHeaderResponseUsesClientPeer(t *testing.T) {
	svc := newService()

	clientReqPayload := buildHeadersFrame(7, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/grpcbin.GRPCBin/Empty"},
		{Name: "content-type", Value: "application/grpc"},
	})
	clientReq := &nefiv1.TraceEvent{
		Protocol:    2,
		Namespace:   "nefi-demo",
		PodName:     "grpc-trafficgen-abc123def-uvw12",
		RemoteNs:    "nefi-demo",
		RemotePod:   "grpcbin",
		Direction:   0,
		Pid:         101,
		Fd:          9,
		TimestampNs: 1_000,
		Payload:     clientReqPayload,
	}
	svc.enrichGRPC(clientReq)
	svc.enrichGRPCPeer(clientReq)

	serverReq := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Direction:   1,
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_000,
		Payload:     []byte(":path\x00/grpcbin.GRPCBin/Empty\x00"),
	}
	svc.enrichGRPCHeader(serverReq)
	svc.enrichGRPCPeer(serverReq)

	serverResp := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Direction:   0,
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_500,
		Payload:     []byte("grpc-status\x000\x00"),
	}
	svc.enrichGRPCHeader(serverResp)
	svc.enrichGRPCPeer(serverResp)

	if serverResp.GrpcPath != "/grpcbin.GRPCBin/Empty" {
		t.Fatalf("GrpcPath: got %q, want /grpcbin.GRPCBin/Empty", serverResp.GrpcPath)
	}
	if serverResp.GrpcStatus != 0 {
		t.Fatalf("GrpcStatus: got %d, want 0", serverResp.GrpcStatus)
	}
	if serverResp.RemoteNs != "nefi-demo" || serverResp.RemotePod != "grpc-trafficgen" {
		t.Fatalf("remote peer: got %s/%s, want nefi-demo/grpc-trafficgen",
			serverResp.RemoteNs, serverResp.RemotePod)
	}
	if serverResp.LatencyNs != 500 {
		t.Fatalf("LatencyNs: got %d, want 500", serverResp.LatencyNs)
	}
}

func TestEnrichGRPCHeaderInvalidStatusDoesNotCloseStream(t *testing.T) {
	svc := newService()

	req := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_000,
		Payload:     []byte(":path\x00/grpcbin.GRPCBin/Empty?token=secret\x00"),
	}
	svc.enrichGRPCHeader(req)
	if req.GrpcPath != "/grpcbin.GRPCBin/Empty" || req.GrpcStatus != -1 || req.GrpcStreamId != 7 {
		t.Fatalf("request metadata = path=%q status=%d stream=%d",
			req.GrpcPath, req.GrpcStatus, req.GrpcStreamId)
	}

	invalidResp := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_250,
		Payload:     []byte("grpc-status\x0017\x00"),
	}
	svc.enrichGRPCHeader(invalidResp)
	if invalidResp.GrpcPath != "" || invalidResp.GrpcStreamId != 0 || invalidResp.GrpcStatus != 0 || invalidResp.LatencyNs != 0 {
		t.Fatalf("invalid status should not close stream or set path: %+v", invalidResp)
	}

	resp := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_500,
		Payload:     []byte("grpc-status\x000\x00"),
	}
	svc.enrichGRPCHeader(resp)
	if resp.GrpcPath != "/grpcbin.GRPCBin/Empty" || resp.GrpcStatus != 0 || resp.GrpcStreamId != 7 {
		t.Fatalf("response metadata = path=%q status=%d stream=%d",
			resp.GrpcPath, resp.GrpcStatus, resp.GrpcStreamId)
	}
	if resp.LatencyNs != 500 {
		t.Fatalf("LatencyNs: got %d, want 500", resp.LatencyNs)
	}
}

func TestEnrichGRPCHeaderInvalidPathIgnored(t *testing.T) {
	svc := newService()

	req := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_000,
		Payload:     []byte(":path\x00grpcbin.GRPCBin/Empty\x00"),
	}
	svc.enrichGRPCHeader(req)
	if req.GrpcPath != "" || req.GrpcStreamId != 0 || req.GrpcStatus != 0 {
		t.Fatalf("invalid path should not produce grpc metadata: %+v", req)
	}

	resp := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Pid:         202,
		Fd:          7,
		TimestampNs: 2_500,
		Payload:     []byte("grpc-status\x000\x00"),
	}
	svc.enrichGRPCHeader(resp)
	if resp.GrpcPath != "" || resp.GrpcStatus != 0 || resp.GrpcStreamId != 7 || resp.LatencyNs != 0 {
		t.Fatalf("invalid path should not be restored on response: %+v", resp)
	}
}

func TestEnrichGRPCPeer_UsesAgentSideMetadataWithoutPayload(t *testing.T) {
	svc := newService()

	clientReq := &nefiv1.TraceEvent{
		Protocol:     14,
		Namespace:    "nefi-demo",
		PodName:      "grpc-trafficgen-abc123def-uvw12",
		RemoteNs:     "nefi-demo",
		RemotePod:    "grpcbin",
		Direction:    0,
		Pid:          101,
		Fd:           7,
		GrpcPath:     "/grpcbin.GRPCBin/Empty",
		GrpcStatus:   -1,
		GrpcStreamId: 7,
	}
	svc.enrichGRPC(clientReq)
	svc.enrichGRPCHeader(clientReq)
	svc.enrichGRPCPeer(clientReq)

	serverResp := &nefiv1.TraceEvent{
		Protocol:     14,
		Namespace:    "nefi-demo",
		PodName:      "grpcbin-fb6747c95-lzwmd",
		Direction:    0,
		Pid:          202,
		Fd:           7,
		GrpcPath:     "/grpcbin.GRPCBin/Empty",
		GrpcStatus:   0,
		GrpcStreamId: 7,
	}
	svc.enrichGRPC(serverResp)
	svc.enrichGRPCHeader(serverResp)
	svc.enrichGRPCPeer(serverResp)

	if serverResp.RemoteNs != "nefi-demo" || serverResp.RemotePod != "grpc-trafficgen" {
		t.Fatalf("remote peer: got %s/%s, want nefi-demo/grpc-trafficgen",
			serverResp.RemoteNs, serverResp.RemotePod)
	}
	if len(serverResp.Payload) != 0 {
		t.Fatalf("Payload length = %d, want 0", len(serverResp.Payload))
	}
}

func TestEnrichGRPCPeer_InvalidStatusDoesNotUseClientPeer(t *testing.T) {
	svc := newService()

	clientReq := &nefiv1.TraceEvent{
		Protocol:     14,
		Namespace:    "nefi-demo",
		PodName:      "grpc-trafficgen-abc123def-uvw12",
		RemoteNs:     "nefi-demo",
		RemotePod:    "grpcbin",
		Direction:    0,
		Pid:          101,
		Fd:           7,
		GrpcPath:     "/grpcbin.GRPCBin/Empty",
		GrpcStatus:   -1,
		GrpcStreamId: 7,
	}
	svc.enrichGRPCPeer(clientReq)

	serverResp := &nefiv1.TraceEvent{
		Protocol:     14,
		Namespace:    "nefi-demo",
		PodName:      "grpcbin-fb6747c95-lzwmd",
		Direction:    0,
		Pid:          202,
		Fd:           7,
		GrpcPath:     "/grpcbin.GRPCBin/Empty",
		GrpcStatus:   17,
		GrpcStreamId: 7,
	}
	svc.enrichGRPCPeer(serverResp)
	if serverResp.RemoteNs != "" || serverResp.RemotePod != "" {
		t.Fatalf("invalid grpc status should not use peer cache: %+v", serverResp)
	}
}

func TestEnrichGRPC_PreservesAgentSideMetadataOverPayload(t *testing.T) {
	svc := newService()
	payload := buildHeadersFrame(99, flagEndHeaders, []hpack.HeaderField{
		{Name: ":path", Value: "/wrong.Service/Method"},
		{Name: "content-type", Value: "application/grpc"},
	})
	ev := &nefiv1.TraceEvent{
		Protocol:     2,
		PodName:      "grpc-client-abc12-def34",
		Pid:          100,
		Fd:           5,
		GrpcPath:     "/right.Service/Method",
		GrpcStatus:   -1,
		GrpcStreamId: 7,
		LatencyNs:    1234,
		Payload:      payload,
	}

	svc.enrichGRPC(ev)

	if ev.GrpcPath != "/right.Service/Method" ||
		ev.GrpcStatus != -1 ||
		ev.GrpcStreamId != 7 ||
		ev.LatencyNs != 1234 {
		t.Fatalf("agent-side gRPC metadata was modified: %+v", ev)
	}
}

func TestEnrichGRPCHeader_PreservesAgentSideMetadataOverPayload(t *testing.T) {
	svc := newService()
	ev := &nefiv1.TraceEvent{
		Protocol:     14,
		PodName:      "grpc-client-abc12-def34",
		Pid:          100,
		Fd:           7,
		GrpcPath:     "/right.Service/Method",
		GrpcStatus:   -1,
		GrpcStreamId: 7,
		LatencyNs:    1234,
		Payload:      []byte(":path\x00/wrong.Service/Method\x00"),
	}

	svc.enrichGRPCHeader(ev)

	if ev.GrpcPath != "/right.Service/Method" ||
		ev.GrpcStatus != -1 ||
		ev.GrpcStreamId != 7 ||
		ev.LatencyNs != 1234 {
		t.Fatalf("agent-side gRPC header metadata was modified: %+v", ev)
	}
}

func TestEnrichHTTP_PreservesAgentSideMetadataWithoutPayload(t *testing.T) {
	svc := newService()
	ev := &nefiv1.TraceEvent{
		Protocol:        1,
		HttpMethod:      "GET",
		HttpPath:        "/api",
		HttpStatus:      200,
		HttpContentType: "application/json",
		LatencyNs:       10_000,
	}

	svc.enrichHTTP(ev)

	if ev.HttpMethod != "GET" || ev.HttpPath != "/api" || ev.HttpStatus != 200 ||
		ev.HttpContentType != "application/json" || ev.LatencyNs != 10_000 {
		t.Fatalf("agent-side HTTP metadata was modified: %+v", ev)
	}
}

func TestEnrichHTTP_PreservesAgentSideMetadataOverPayload(t *testing.T) {
	svc := newService()
	ev := &nefiv1.TraceEvent{
		Protocol:        1,
		HttpMethod:      "POST",
		HttpPath:        "/right",
		HttpStatus:      201,
		HttpContentType: "application/json",
		LatencyNs:       10_000,
		Payload:         []byte("GET /wrong HTTP/1.1\r\nContent-Type: text/plain\r\n\r\n"),
	}

	svc.enrichHTTP(ev)

	if ev.HttpMethod != "POST" || ev.HttpPath != "/right" || ev.HttpStatus != 201 ||
		ev.HttpContentType != "application/json" || ev.LatencyNs != 10_000 {
		t.Fatalf("agent-side HTTP metadata was modified: %+v", ev)
	}
}

func TestProcessTraceEventStripsPayloadBeforeStore(t *testing.T) {
	st := store.New(10)
	defer st.Close()
	svc := New(st, nil)

	svc.processTraceEvent(&nefiv1.TraceEvent{
		Protocol:           1,
		Namespace:          "default",
		PodName:            "client-abc12-def34",
		HttpMethod:         "GET",
		HttpPath:           "/api?token=secret",
		HttpStatus:         200,
		GrpcPath:           "/pkg.Service/Call?token=secret",
		GrpcStatus:         0,
		GrpcStreamId:       7,
		SemanticProtocol:   model.SemanticProtocolDNS,
		SemanticOperation:  " A ",
		SemanticResource:   strings.Repeat("api.", 100),
		SemanticStatus:     " NOERROR ",
		SemanticAttributes: map[string]string{"qtype": "A", "payload": "secret-payload"},
		Payload:            []byte("HTTP/1.1 200 OK\r\nAuthorization: bearer-token\r\n\r\n"),
	})

	recent := st.Recent(1)
	if len(recent) != 1 {
		t.Fatalf("stored events = %d, want 1", len(recent))
	}
	if len(recent[0].Payload) != 0 {
		t.Fatalf("stored payload length = %d, want 0", len(recent[0].Payload))
	}
	if recent[0].HttpMethod != "GET" || recent[0].HttpPath != "/api" || recent[0].HttpStatus != 200 ||
		recent[0].GrpcPath != "/pkg.Service/Call" || recent[0].GrpcStatus != 0 || recent[0].GrpcStreamId != 7 {
		t.Fatalf("metadata not preserved after payload strip: %+v", recent[0])
	}
	if strings.Contains(recent[0].HttpPath, "secret") || strings.Contains(recent[0].GrpcPath, "secret") {
		t.Fatalf("stored path leaked query string: %+v", recent[0])
	}
	if recent[0].SemanticAttributes["qtype"] != "A" || recent[0].SemanticAttributes["payload"] != "" {
		t.Fatalf("semantic attributes were not filtered before store: %+v", recent[0].SemanticAttributes)
	}
	if recent[0].SemanticOperation != "A" || recent[0].SemanticStatus != "NOERROR" {
		t.Fatalf("semantic fields were not trimmed before store: operation=%q status=%q", recent[0].SemanticOperation, recent[0].SemanticStatus)
	}
	if len(recent[0].SemanticResource) <= model.SemanticFieldValueLimit || !strings.HasSuffix(recent[0].SemanticResource, "...") {
		t.Fatalf("semantic resource was not capped before store: len=%d value=%q", len(recent[0].SemanticResource), recent[0].SemanticResource)
	}
}

func TestEnrichGRPCPeer_AmbiguousClientPeerSkipped(t *testing.T) {
	svc := newService()

	for _, podName := range []string{
		"grpc-trafficgen-abc123def-uvw12",
		"other-client-abc123def-uvw12",
	} {
		payload := buildHeadersFrame(11, flagEndHeaders, []hpack.HeaderField{
			{Name: ":path", Value: "/grpcbin.GRPCBin/Empty"},
			{Name: "content-type", Value: "application/grpc"},
		})
		ev := &nefiv1.TraceEvent{
			Protocol:    2,
			Namespace:   "nefi-demo",
			PodName:     podName,
			RemoteNs:    "nefi-demo",
			RemotePod:   "grpcbin",
			Direction:   0,
			Pid:         101,
			Fd:          9,
			TimestampNs: 1_000,
			Payload:     payload,
		}
		svc.enrichGRPC(ev)
		svc.enrichGRPCPeer(ev)
	}

	serverReq := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Direction:   1,
		Pid:         202,
		Fd:          11,
		TimestampNs: 2_000,
		Payload:     []byte(":path\x00/grpcbin.GRPCBin/Empty\x00"),
	}
	svc.enrichGRPCHeader(serverReq)
	svc.enrichGRPCPeer(serverReq)

	serverResp := &nefiv1.TraceEvent{
		Protocol:    14,
		Namespace:   "nefi-demo",
		PodName:     "grpcbin-fb6747c95-lzwmd",
		Direction:   0,
		Pid:         202,
		Fd:          11,
		TimestampNs: 2_500,
		Payload:     []byte("grpc-status\x000\x00"),
	}
	svc.enrichGRPCHeader(serverResp)
	svc.enrichGRPCPeer(serverResp)

	if serverResp.RemotePod != "" || serverResp.RemoteNs != "" {
		t.Fatalf("ambiguous peer should not be filled, got %s/%s",
			serverResp.RemoteNs, serverResp.RemotePod)
	}
}
