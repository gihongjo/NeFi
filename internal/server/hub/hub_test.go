package hub

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/aggregator"
	servermetrics "github.com/gihongjo/nefi/internal/server/metrics"
)

func TestCheckOriginAllowsSameHost(t *testing.T) {
	h := &Hub{origins: map[string]struct{}{}}
	r := httptest.NewRequest("GET", "http://nefi.example/ws", nil)
	r.Header.Set("Origin", "http://nefi.example")

	if !h.checkOrigin(r) {
		t.Fatal("same-host origin was rejected")
	}
}

func TestCheckOriginRejectsUnknownCrossOrigin(t *testing.T) {
	h := &Hub{origins: map[string]struct{}{}}
	r := httptest.NewRequest("GET", "http://nefi.example/ws", nil)
	r.Header.Set("Origin", "http://evil.example")

	if h.checkOrigin(r) {
		t.Fatal("unknown cross-origin request was allowed")
	}
}

func TestCheckOriginAllowsConfiguredOrigin(t *testing.T) {
	h := &Hub{origins: map[string]struct{}{"http://ui.example": {}}}
	r := httptest.NewRequest("GET", "http://nefi.example/ws", nil)
	r.Header.Set("Origin", "http://ui.example")

	if !h.checkOrigin(r) {
		t.Fatal("configured cross-origin request was rejected")
	}
}

func TestBroadcastCountsClientDrops(t *testing.T) {
	metrics := servermetrics.New()
	c := &client{send: make(chan []byte, 1)}
	c.send <- []byte("already full")
	h := &Hub{
		clients: map[*client]struct{}{c: {}},
		metrics: metrics,
	}

	h.broadcast([]byte("drop me"))

	if got := metrics.Snapshot().HubClientDrops; got != 1 {
		t.Fatalf("hub client drops = %d, want 1", got)
	}
}

func TestBroadcastDropWithoutMetricsDoesNotPanic(t *testing.T) {
	c := &client{send: make(chan []byte, 1)}
	c.send <- []byte("already full")
	h := &Hub{
		clients: map[*client]struct{}{c: {}},
	}

	h.broadcast([]byte("drop me"))
}

func TestMarshalStatsIncludesEndpointProtocol(t *testing.T) {
	data, err := marshalStats([]aggregator.EndpointStat{
		{
			Namespace:    "ns",
			WorkloadName: "client",
			PodName:      "client-abcdef123-abcde",
			Protocol:     model.SemanticProtocolRedis,
			Method:       "GET",
			Path:         "/shared",
			Total:        1,
			Success:      1,
			SuccessRate:  100,
			AvgLatencyMs: 20,
		},
	})
	if err != nil {
		t.Fatalf("marshal stats: %v", err)
	}

	var stats WsStats
	if err := json.Unmarshal(data, &stats); err != nil {
		t.Fatalf("unmarshal stats: %v", err)
	}
	if stats.Type != "stats" || stats.WindowSec != aggregator.DefaultWindowSec {
		t.Fatalf("stats envelope = %+v", stats)
	}
	if len(stats.Endpoints) != 1 {
		t.Fatalf("endpoints = %+v, want 1", stats.Endpoints)
	}
	endpoint := stats.Endpoints[0]
	if endpoint.Protocol != model.SemanticProtocolRedis ||
		endpoint.Method != "GET" ||
		endpoint.Path != "/shared" ||
		endpoint.AvgLatencyMs != 20 {
		t.Fatalf("endpoint stats = %+v", endpoint)
	}
	if !strings.Contains(string(data), `"protocol":"redis"`) {
		t.Fatalf("stats JSON did not include endpoint protocol: %s", string(data))
	}
}

func TestMarshalStatsPreservesProtocolSeparatedEndpointStats(t *testing.T) {
	data, err := marshalStats([]aggregator.EndpointStat{
		{
			Namespace:    "ns",
			WorkloadName: "client",
			PodName:      "client-abcdef123-abcde",
			Protocol:     model.SemanticProtocolHTTP,
			Method:       "GET",
			Path:         "/shared",
			Total:        1,
			Success:      1,
			SuccessRate:  100,
			AvgLatencyMs: 10,
		},
		{
			Namespace:    "ns",
			WorkloadName: "client",
			PodName:      "client-abcdef123-abcde",
			Protocol:     model.SemanticProtocolRedis,
			Method:       "GET",
			Path:         "/shared",
			Total:        1,
			Success:      1,
			SuccessRate:  100,
			AvgLatencyMs: 20,
		},
	})
	if err != nil {
		t.Fatalf("marshal stats: %v", err)
	}

	var stats WsStats
	if err := json.Unmarshal(data, &stats); err != nil {
		t.Fatalf("unmarshal stats: %v", err)
	}
	if len(stats.Endpoints) != 2 {
		t.Fatalf("endpoints = %+v, want separate HTTP and Redis endpoint stats", stats.Endpoints)
	}

	byProtocol := map[string]aggregator.EndpointStat{}
	for _, endpoint := range stats.Endpoints {
		byProtocol[endpoint.Protocol] = endpoint
	}
	httpStat, ok := byProtocol[model.SemanticProtocolHTTP]
	if !ok {
		t.Fatalf("missing HTTP stat in %+v", stats.Endpoints)
	}
	redisStat, ok := byProtocol[model.SemanticProtocolRedis]
	if !ok {
		t.Fatalf("missing Redis stat in %+v", stats.Endpoints)
	}
	if httpStat.Method != "GET" || httpStat.Path != "/shared" || httpStat.AvgLatencyMs != 10 {
		t.Fatalf("HTTP stat = %+v, want GET /shared avg 10ms", httpStat)
	}
	if redisStat.Method != "GET" || redisStat.Path != "/shared" || redisStat.AvgLatencyMs != 20 {
		t.Fatalf("Redis stat = %+v, want GET /shared avg 20ms", redisStat)
	}
}

func TestMarshalEventDoesNotExposePayload(t *testing.T) {
	data, err := marshalEvent(&nefiv1.TraceEvent{
		Protocol:   1,
		Namespace:  "default",
		PodName:    "client-abc12-def34",
		HttpMethod: "GET",
		HttpPath:   "/api?token=secret",
		HttpStatus: 200,
		GrpcPath:   "/pkg.Service/Call?token=secret",
		GrpcStatus: 0,
		Payload:    []byte("GET /secret HTTP/1.1\r\nAuthorization: bearer-token\r\n\r\n"),
	})
	if err != nil {
		t.Fatalf("marshal event: %v", err)
	}

	var raw map[string]any
	if err := json.Unmarshal(data, &raw); err != nil {
		t.Fatalf("unmarshal event: %v", err)
	}
	if _, ok := raw["payload"]; ok {
		t.Fatalf("payload field should not be exposed: %#v", raw)
	}
	if strings.Contains(string(data), "bearer-token") {
		t.Fatalf("payload bytes leaked in websocket event: %s", string(data))
	}
	var ev WsEvent
	if err := json.Unmarshal(data, &ev); err != nil {
		t.Fatalf("unmarshal event: %v", err)
	}
	if ev.HttpPath != "/api" || ev.GrpcPath != "/pkg.Service/Call" {
		t.Fatalf("path metadata was not filtered: %+v", ev)
	}
	if strings.Contains(string(data), "token=secret") {
		t.Fatalf("path query leaked in websocket event: %s", string(data))
	}
}

func TestMarshalEventIncludesGenericSemanticMetadata(t *testing.T) {
	data, err := marshalEvent(&nefiv1.TraceEvent{
		Protocol:           uint32(model.ProtoDNS),
		Namespace:          "default",
		PodName:            "client-abc12-def34",
		SemanticProtocol:   model.SemanticProtocolDNS,
		SemanticOperation:  " A ",
		SemanticResource:   strings.Repeat("api.", 100),
		SemanticStatusCode: 0,
		SemanticStatus:     " NOERROR ",
		SemanticResult:     uint32(model.SemanticResultSuccess),
		SemanticAttributes: map[string]string{"qtype": "A", "rcode": "NOERROR", "payload": "secret-payload"},
		SemanticTruncated:  true,
	})
	if err != nil {
		t.Fatalf("marshal event: %v", err)
	}

	var ev WsEvent
	if err := json.Unmarshal(data, &ev); err != nil {
		t.Fatalf("unmarshal event: %v", err)
	}
	if ev.SemanticProtocol != model.SemanticProtocolDNS ||
		ev.SemanticOperation != "A" ||
		ev.SemanticStatus != "NOERROR" ||
		ev.SemanticResult != uint32(model.SemanticResultSuccess) ||
		!ev.SemanticTruncated {
		t.Fatalf("semantic websocket event = %+v", ev)
	}
	if len(ev.SemanticResource) <= model.SemanticFieldValueLimit || !strings.HasSuffix(ev.SemanticResource, "...") {
		t.Fatalf("semantic resource was not capped in websocket event: len=%d value=%q", len(ev.SemanticResource), ev.SemanticResource)
	}
	if ev.SemanticAttributes["qtype"] != "A" || ev.SemanticAttributes["rcode"] != "NOERROR" {
		t.Fatalf("semantic attributes = %+v", ev.SemanticAttributes)
	}
	if ev.SemanticAttributes["payload"] != "" {
		t.Fatalf("unsafe semantic attribute should be filtered: %+v", ev.SemanticAttributes)
	}
}
