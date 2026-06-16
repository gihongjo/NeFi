package hub

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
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

func TestMarshalEventDoesNotExposePayload(t *testing.T) {
	data, err := marshalEvent(&nefiv1.TraceEvent{
		Protocol:   1,
		Namespace:  "default",
		PodName:    "client-abc12-def34",
		HttpMethod: "GET",
		HttpPath:   "/api",
		HttpStatus: 200,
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
}
