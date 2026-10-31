//go:build linux

package main

import (
	"fmt"
	"regexp"
	"sort"
	"strings"

	agentebpf "github.com/gihongjo/nefi/internal/agent/ebpf"
	agentk8s "github.com/gihongjo/nefi/internal/agent/k8s"
	agentpolicy "github.com/gihongjo/nefi/internal/agent/policy"
)

var (
	deploymentPodPattern  = regexp.MustCompile(`^(.+)-[a-z0-9]{9,10}-[a-z0-9]{5}$`)
	statefulSetPodPattern = regexp.MustCompile(`^(.+)-\d+$`)
)

const (
	grpcUprobeOptInKey = "nefi.io/grpc-uprobe"
	tlsUprobeOptInKey  = "nefi.io/tls-uprobe"
)

type podResolver interface {
	Resolve(pid uint32) *agentk8s.PodInfo
}

type workloadTarget struct {
	namespace string
	workload  string
}

type workloadTargetSet map[workloadTarget]struct{}

func newWorkloadTargetSet(values []string) (workloadTargetSet, error) {
	targets := make(workloadTargetSet)
	for _, value := range values {
		value = strings.TrimSpace(value)
		if value == "" {
			continue
		}
		ns, workload, ok := strings.Cut(value, "/")
		ns = strings.TrimSpace(ns)
		workload = strings.TrimSpace(workload)
		if !ok || ns == "" || workload == "" {
			return nil, fmt.Errorf("target %q must be namespace/workload", value)
		}
		targets[workloadTarget{namespace: ns, workload: workload}] = struct{}{}
	}
	return targets, nil
}

func (s workloadTargetSet) empty() bool {
	return len(s) == 0
}

func (s workloadTargetSet) String() string {
	values := make([]string, 0, len(s))
	for target := range s {
		values = append(values, target.namespace+"/"+target.workload)
	}
	sort.Strings(values)
	return strings.Join(values, ",")
}

func (s workloadTargetSet) allowsPod(pod *agentk8s.PodInfo) bool {
	if len(s) == 0 || pod == nil || pod.Namespace == "" || pod.PodName == "" {
		return false
	}
	_, ok := s[workloadTarget{
		namespace: pod.Namespace,
		workload:  workloadNameForPod(pod.PodName),
	}]
	return ok
}

func workloadNameForPod(podName string) string {
	if m := deploymentPodPattern.FindStringSubmatch(podName); m != nil {
		return m[1]
	}
	if m := statefulSetPodPattern.FindStringSubmatch(podName); m != nil {
		return m[1]
	}
	return podName
}

func uprobeOptedIn(pod *agentk8s.PodInfo, key string) bool {
	if pod == nil {
		return false
	}
	if optInValueEnabled(pod.Annotations[key]) {
		return true
	}
	return optInValueEnabled(pod.Labels[key])
}

func optInValueEnabled(value string) bool {
	switch strings.ToLower(strings.TrimSpace(value)) {
	case "1", "true", "yes", "enabled":
		return true
	default:
		return false
	}
}

func newGRPCUprobePIDFilter(resolver podResolver, targetPolicy *agentpolicy.Policy, targets workloadTargetSet) agentebpf.PIDFilter {
	return newOptInUprobePIDFilter(resolver, targetPolicy, targets, grpcUprobeOptInKey)
}

func newTLSUprobePIDFilter(resolver podResolver, targetPolicy *agentpolicy.Policy, targets workloadTargetSet) agentebpf.PIDFilter {
	return newOptInUprobePIDFilter(resolver, targetPolicy, targets, tlsUprobeOptInKey)
}

func newOptInUprobePIDFilter(resolver podResolver, targetPolicy *agentpolicy.Policy, targets workloadTargetSet, optInKey string) agentebpf.PIDFilter {
	return func(pid uint32, exePath, comm string) bool {
		if resolver == nil {
			return false
		}
		pod := resolver.Resolve(pid)
		if !targets.allowsPod(pod) && !uprobeOptedIn(pod, optInKey) {
			return false
		}
		return targetPolicy.Allow(
			&agentpolicy.PodInfo{Namespace: pod.Namespace, PodName: pod.PodName},
			agentpolicy.ProcessInfo{Comm: comm, ExePath: exePath},
		)
	}
}
