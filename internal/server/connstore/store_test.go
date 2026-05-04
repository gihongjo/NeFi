package connstore

import (
	"testing"
	"time"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
)

func TestAddHintUsesDirection(t *testing.T) {
	s := New(time.Minute)
	s.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "default",
		PodName:       "server-abcdef123-aaaaa",
		RemoteNs:      "default",
		RemotePod:     "client-abcdef123-bbbbb",
		ConnDirection: DirectionRemoteToLocal,
	})

	edges := s.Snapshot("")
	if len(edges) != 1 {
		t.Fatalf("edges = %d, want 1", len(edges))
	}
	if edges[0].Key.Src != "default/client" || edges[0].Key.Dst != "default/server" {
		t.Fatalf("edge = %s -> %s", edges[0].Key.Src, edges[0].Key.Dst)
	}
}

func TestSnapshotExpiresOldHints(t *testing.T) {
	s := New(time.Nanosecond)
	s.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "default",
		PodName:       "frontend-abcdef123-aaaaa",
		RemoteIp:      0x0a000001,
		ConnDirection: DirectionLocalToRemote,
	})

	time.Sleep(time.Millisecond)
	if edges := s.Snapshot(""); len(edges) != 0 {
		t.Fatalf("edges = %d, want 0 after expiry", len(edges))
	}
}
