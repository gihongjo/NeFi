package connstore

import (
	"testing"
	"time"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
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

func TestAddHintKeepsNodeEndpointName(t *testing.T) {
	s := New(time.Minute)
	s.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "cloudflare",
		PodName:       "cloudflare-tunnel-cloudflare-tunnel-remote-6d5d6b9df8-fm76v",
		RemoteNs:      model.NodeEndpointNamespace,
		RemotePod:     "main-cluster01-default-worker-node-1",
		ConnDirection: DirectionRemoteToLocal,
	})

	edges := s.Snapshot("")
	if len(edges) != 1 {
		t.Fatalf("edges = %d, want 1", len(edges))
	}
	if edges[0].Key.Src != "node/main-cluster01-default-worker-node-1" ||
		edges[0].Key.Dst != "cloudflare/cloudflare-tunnel-cloudflare-tunnel-remote" {
		t.Fatalf("edge = %s -> %s", edges[0].Key.Src, edges[0].Key.Dst)
	}
}

func TestAddHintKeepsServiceEndpointType(t *testing.T) {
	s := New(time.Minute)
	s.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "default",
		PodName:       "frontend-abcdef123-bbb22",
		RemoteNs:      "default",
		RemotePod:     "kubernetes",
		RemoteKind:    model.EndpointKindService,
		ConnDirection: DirectionLocalToRemote,
	})

	edges := s.Snapshot("")
	if len(edges) != 1 {
		t.Fatalf("edges = %d, want 1", len(edges))
	}
	if edges[0].Key.Src != "default/frontend" ||
		edges[0].Key.Dst != "service/default/kubernetes" {
		t.Fatalf("edge = %s -> %s", edges[0].Key.Src, edges[0].Key.Dst)
	}
	if edges[0].SourceType != model.EndpointKindWorkload ||
		edges[0].TargetType != model.EndpointKindService {
		t.Fatalf("edge types = %s -> %s", edges[0].SourceType, edges[0].TargetType)
	}
}
