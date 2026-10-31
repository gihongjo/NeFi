//go:build linux

package main

import (
	"testing"

	agentk8s "github.com/gihongjo/nefi/internal/agent/k8s"
	agentpolicy "github.com/gihongjo/nefi/internal/agent/policy"
)

type stubPodResolver map[uint32]*agentk8s.PodInfo

func (s stubPodResolver) Resolve(pid uint32) *agentk8s.PodInfo {
	return s[pid]
}

func TestWorkloadNameForPodDeployment(t *testing.T) {
	got := workloadNameForPod("grpcbin-fb6747c95-lzwmd")
	if got != "grpcbin" {
		t.Fatalf("workloadNameForPod = %q, want grpcbin", got)
	}
}

func TestWorkloadNameForPodStatefulSet(t *testing.T) {
	got := workloadNameForPod("redis-0")
	if got != "redis" {
		t.Fatalf("workloadNameForPod = %q, want redis", got)
	}
}

func TestNewWorkloadTargetSetRejectsInvalidTarget(t *testing.T) {
	if _, err := newWorkloadTargetSet([]string{"nefi-demo"}); err == nil {
		t.Fatalf("expected invalid target error")
	}
}

func TestGRPCUprobePIDFilterAllowsOnlyTargetWorkload(t *testing.T) {
	targets, err := newWorkloadTargetSet([]string{"nefi-demo/grpcbin"})
	if err != nil {
		t.Fatalf("newWorkloadTargetSet: %v", err)
	}
	filter := newGRPCUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "grpcbin-fb6747c95-lzwmd"},
		102: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "catalog-656958cd59-9vd82"},
	}, agentpolicy.New(agentpolicy.Config{}), targets)

	if !filter(101, "/usr/local/bin/grpcbin", "grpcbin") {
		t.Fatalf("target grpcbin pod should be allowed")
	}
	if filter(102, "/app/catalog", "catalog") {
		t.Fatalf("non-target workload should be denied")
	}
}

func TestGRPCUprobePIDFilterAllowsAnnotationOptIn(t *testing.T) {
	filter := newGRPCUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{
			Namespace: "nefi-demo",
			PodName:   "grpcbin-fb6747c95-lzwmd",
			Annotations: map[string]string{
				grpcUprobeOptInKey: "enabled",
			},
		},
		102: &agentk8s.PodInfo{
			Namespace: "nefi-demo",
			PodName:   "catalog-656958cd59-9vd82",
		},
	}, agentpolicy.New(agentpolicy.Config{}), nil)

	if !filter(101, "/usr/local/bin/grpcbin", "grpcbin") {
		t.Fatalf("annotation opt-in pod should be allowed")
	}
	if filter(102, "/app/catalog", "catalog") {
		t.Fatalf("pod without opt-in should be denied")
	}
}

func TestGRPCUprobeTargetResolverUsesWorkloadName(t *testing.T) {
	resolve := grpcUprobeTargetResolver(stubPodResolver{
		101: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "grpcbin-fb6747c95-lzwmd"},
	})

	if got := resolve(101); got != "nefi-demo/grpcbin" {
		t.Fatalf("target = %q, want nefi-demo/grpcbin", got)
	}
	if got := resolve(102); got != "" {
		t.Fatalf("unknown target = %q, want empty", got)
	}
}

func TestGRPCUprobePIDFilterAllowsLabelOptIn(t *testing.T) {
	filter := newGRPCUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{
			Namespace: "nefi-demo",
			PodName:   "grpcbin-fb6747c95-lzwmd",
			Labels: map[string]string{
				grpcUprobeOptInKey: "true",
			},
		},
	}, agentpolicy.New(agentpolicy.Config{}), nil)

	if !filter(101, "/usr/local/bin/grpcbin", "grpcbin") {
		t.Fatalf("label opt-in pod should be allowed")
	}
}

func TestGRPCUprobePIDFilterKeepsBasePolicyDeny(t *testing.T) {
	targets, err := newWorkloadTargetSet([]string{"kube-system/grpcbin", "nefi-demo/grpcbin"})
	if err != nil {
		t.Fatalf("newWorkloadTargetSet: %v", err)
	}
	filter := newGRPCUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{Namespace: "kube-system", PodName: "grpcbin-fb6747c95-lzwmd"},
		102: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "grpcbin-fb6747c95-lzwmd"},
	}, agentpolicy.New(agentpolicy.Config{}), targets)

	if filter(101, "/usr/local/bin/grpcbin", "grpcbin") {
		t.Fatalf("system namespace target should still be denied by base policy")
	}
	if filter(102, "/usr/bin/containerd", "containerd") {
		t.Fatalf("denied process should still be denied by base policy")
	}
}

func TestGRPCUprobePIDFilterEmptyTargetsFailClosed(t *testing.T) {
	filter := newGRPCUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "grpcbin-fb6747c95-lzwmd"},
	}, agentpolicy.New(agentpolicy.Config{}), nil)

	if filter(101, "/usr/local/bin/grpcbin", "grpcbin") {
		t.Fatalf("empty target set without metadata opt-in should fail closed")
	}
}

func TestTLSUprobePIDFilterAllowsOnlyTargetWorkload(t *testing.T) {
	targets, err := newWorkloadTargetSet([]string{"nefi-demo/openssl-client"})
	if err != nil {
		t.Fatalf("newWorkloadTargetSet: %v", err)
	}
	filter := newTLSUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "openssl-client-fb6747c95-lzwmd"},
		102: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "catalog-656958cd59-9vd82"},
	}, agentpolicy.New(agentpolicy.Config{}), targets)

	if !filter(101, "/usr/local/bin/openssl-client", "openssl-client") {
		t.Fatal("explicit TLS target should be allowed")
	}
	if filter(102, "/app/catalog", "catalog") {
		t.Fatal("non-target TLS workload should be denied")
	}
}

func TestTLSUprobePIDFilterAllowsTLSMetadataOptInOnly(t *testing.T) {
	filter := newTLSUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{
			Namespace: "nefi-demo",
			PodName:   "openssl-client-fb6747c95-lzwmd",
			Annotations: map[string]string{
				tlsUprobeOptInKey: "enabled",
			},
		},
		102: &agentk8s.PodInfo{
			Namespace: "nefi-demo",
			PodName:   "grpcbin-fb6747c95-lzwmd",
			Annotations: map[string]string{
				grpcUprobeOptInKey: "enabled",
			},
		},
	}, agentpolicy.New(agentpolicy.Config{}), nil)

	if !filter(101, "/usr/local/bin/openssl-client", "openssl-client") {
		t.Fatal("TLS annotation opt-in should be allowed")
	}
	if filter(102, "/usr/local/bin/grpcbin", "grpcbin") {
		t.Fatal("gRPC-only annotation must not opt a workload into TLS capture")
	}
}

func TestTLSUprobePIDFilterEmptyTargetsFailClosed(t *testing.T) {
	filter := newTLSUprobePIDFilter(stubPodResolver{
		101: &agentk8s.PodInfo{Namespace: "nefi-demo", PodName: "openssl-client-fb6747c95-lzwmd"},
	}, agentpolicy.New(agentpolicy.Config{}), nil)

	if filter(101, "/usr/local/bin/openssl-client", "openssl-client") {
		t.Fatal("empty TLS target set without metadata opt-in should fail closed")
	}
}

func TestGRPCUprobeOptInValues(t *testing.T) {
	enabled := []string{"1", "true", "yes", "enabled", " TRUE "}
	for _, value := range enabled {
		if !optInValueEnabled(value) {
			t.Fatalf("value %q should enable opt-in", value)
		}
	}

	disabled := []string{"", "0", "false", "disabled", "no"}
	for _, value := range disabled {
		if optInValueEnabled(value) {
			t.Fatalf("value %q should not enable opt-in", value)
		}
	}
}
