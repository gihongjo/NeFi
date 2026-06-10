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
		t.Fatalf("empty target set should fail closed")
	}
}
