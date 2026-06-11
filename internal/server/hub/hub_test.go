package hub

import (
	"net/http/httptest"
	"testing"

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
