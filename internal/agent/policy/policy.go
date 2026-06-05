package policy

import (
	"path/filepath"
	"strings"
)

const (
	TraceScopeAllAppNamespaces = "all-app-namespaces"
	TraceScopeNamespaces       = "namespaces"
)

type Config struct {
	TraceScope               string
	TraceNamespaces          []string
	ExcludeNamespaces        []string
	DenyProcesses            []string
	AllowUnresolvedProcesses bool
}

type PodInfo struct {
	Namespace string
	PodName   string
}

type ProcessInfo struct {
	Comm    string
	ExePath string
}

type Decision struct {
	Allowed bool
	Reason  string
}

type Policy struct {
	traceScope        string
	traceNamespaces   map[string]struct{}
	excludeNamespaces map[string]struct{}
	systemNamespaces  map[string]struct{}
	denyProcesses     []string
	allowUnresolved   bool
}

func DefaultExcludeNamespaces() []string {
	return []string{
		"kube-system",
		"kube-public",
		"kube-node-lease",
		"nefi",
		"calico-system",
		"tigera-operator",
	}
}

func DefaultDenyProcesses() []string {
	return []string{
		"calico*",
		"kubelet",
		"containerd",
		"containerd-shim*",
		"dockerd",
		"etcd",
		"kube-proxy",
		"coredns",
		"kube-apiserver",
		"kube-controller-manager",
		"kube-scheduler",
	}
}

func New(cfg Config) *Policy {
	scope := strings.TrimSpace(cfg.TraceScope)
	if scope == "" {
		scope = TraceScopeAllAppNamespaces
	}

	system := makeSet(DefaultExcludeNamespaces())
	return &Policy{
		traceScope:        scope,
		traceNamespaces:   makeSet(cfg.TraceNamespaces),
		excludeNamespaces: makeSet(mergeLists(DefaultExcludeNamespaces(), cfg.ExcludeNamespaces)),
		systemNamespaces:  system,
		denyProcesses:     mergeLists(DefaultDenyProcesses(), cfg.DenyProcesses),
		allowUnresolved:   cfg.AllowUnresolvedProcesses,
	}
}

func (p *Policy) Evaluate(pod *PodInfo, proc ProcessInfo) Decision {
	if p == nil {
		return Decision{Allowed: false, Reason: "missing_policy"}
	}
	if pod == nil || pod.Namespace == "" || pod.PodName == "" {
		if p.allowUnresolved {
			return p.evaluateProcess(proc)
		}
		return Decision{Allowed: false, Reason: "unresolved_process"}
	}
	if _, ok := p.systemNamespaces[pod.Namespace]; ok {
		return Decision{Allowed: false, Reason: "system_namespace"}
	}
	if _, ok := p.excludeNamespaces[pod.Namespace]; ok {
		return Decision{Allowed: false, Reason: "excluded_namespace"}
	}
	switch p.traceScope {
	case TraceScopeAllAppNamespaces:
	case TraceScopeNamespaces:
		if _, ok := p.traceNamespaces[pod.Namespace]; !ok {
			return Decision{Allowed: false, Reason: "namespace_not_selected"}
		}
	default:
		return Decision{Allowed: false, Reason: "invalid_trace_scope"}
	}
	return p.evaluateProcess(proc)
}

func (p *Policy) Allow(pod *PodInfo, proc ProcessInfo) bool {
	return p.Evaluate(pod, proc).Allowed
}

func (p *Policy) evaluateProcess(proc ProcessInfo) Decision {
	if p.isDeniedProcess(proc) {
		return Decision{Allowed: false, Reason: "denied_process"}
	}
	return Decision{Allowed: true, Reason: "allowed"}
}

func (p *Policy) isDeniedProcess(proc ProcessInfo) bool {
	comm := strings.TrimSpace(proc.Comm)
	exe := strings.TrimSpace(proc.ExePath)
	base := filepath.Base(exe)
	for _, pattern := range p.denyProcesses {
		if matchProcess(pattern, comm) || matchProcess(pattern, base) || matchProcess(pattern, exe) {
			return true
		}
	}
	return false
}

func matchProcess(pattern, value string) bool {
	pattern = strings.TrimSpace(pattern)
	value = strings.TrimSpace(value)
	if pattern == "" || value == "" {
		return false
	}
	if strings.HasSuffix(pattern, "*") {
		return strings.HasPrefix(value, strings.TrimSuffix(pattern, "*"))
	}
	return value == pattern
}

func makeSet(values []string) map[string]struct{} {
	set := make(map[string]struct{})
	for _, value := range values {
		value = strings.TrimSpace(value)
		if value != "" {
			set[value] = struct{}{}
		}
	}
	return set
}

func mergeLists(lists ...[]string) []string {
	seen := make(map[string]struct{})
	out := make([]string, 0)
	for _, values := range lists {
		for _, value := range values {
			value = strings.TrimSpace(value)
			if value == "" {
				continue
			}
			if _, ok := seen[value]; ok {
				continue
			}
			seen[value] = struct{}{}
			out = append(out, value)
		}
	}
	return out
}
