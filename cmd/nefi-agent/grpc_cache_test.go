//go:build linux

package main

import (
	"testing"

	"github.com/gihongjo/nefi/internal/model"
)

func resetGRPCTestCaches() {
	grpcStreamMu.Lock()
	defer grpcStreamMu.Unlock()
	grpcStreamCache = make(map[grpcStreamKey]grpcStreamVal)
	grpcPIDRemoteCache = make(map[uint32]map[grpcRemoteKey]grpcStreamVal)
}

func TestGRPCPIDRemoteFallbackReturnsSinglePeer(t *testing.T) {
	resetGRPCTestCaches()

	setGRPCPIDRemote(100, 0x0a000001, "default", "grpcbin-abc", model.EndpointKindService)

	ip, ns, pod, kind, ok := getGRPCPIDRemote(100)
	if !ok {
		t.Fatalf("expected single peer fallback")
	}
	if ip != 0x0a000001 || ns != "default" || pod != "grpcbin-abc" || kind != model.EndpointKindService {
		t.Fatalf("fallback = ip=%x ns=%q pod=%q kind=%q", ip, ns, pod, kind)
	}
}

func TestGRPCPIDRemoteFallbackRejectsMultiplePeers(t *testing.T) {
	resetGRPCTestCaches()

	setGRPCPIDRemote(100, 0x0a000001, "default", "grpcbin-a", model.EndpointKindWorkload)
	setGRPCPIDRemote(100, 0x0a000002, "default", "grpcbin-b", model.EndpointKindWorkload)

	if _, _, _, _, ok := getGRPCPIDRemote(100); ok {
		t.Fatalf("multiple active peers should not be used as fallback")
	}
}

func TestInferConnDirectionServiceRemoteIsClientSide(t *testing.T) {
	if got := inferConnDirection(9000, 9000, true); got != connDirLocalToRemote {
		t.Fatalf("direction = %d, want local-to-remote", got)
	}
}

func TestInferConnDirectionEphemeralToServicePort(t *testing.T) {
	if got := inferConnDirection(40778, 9000, false); got != connDirLocalToRemote {
		t.Fatalf("direction = %d, want local-to-remote", got)
	}
}

func TestInferConnDirectionServicePortToEphemeral(t *testing.T) {
	if got := inferConnDirection(9000, 40778, false); got != connDirRemoteToLocal {
		t.Fatalf("direction = %d, want remote-to-local", got)
	}
}

func TestInferConnDirectionAmbiguousPorts(t *testing.T) {
	if got := inferConnDirection(40778, 40779, false); got != connDirUnknown {
		t.Fatalf("direction = %d, want unknown", got)
	}
}
