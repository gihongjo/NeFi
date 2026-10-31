package policy

import "testing"

func TestDefaultPolicyAllowsApplicationNamespace(t *testing.T) {
	p := New(Config{})
	decision := p.Evaluate(&PodInfo{Namespace: "shop", PodName: "checkout-abc"}, ProcessInfo{Comm: "checkout", ExePath: "/app/checkout"})
	if !decision.Allowed {
		t.Fatalf("allowed = false, reason=%s", decision.Reason)
	}
}

func TestDefaultPolicyDeniesSystemNamespace(t *testing.T) {
	p := New(Config{})
	decision := p.Evaluate(&PodInfo{Namespace: "kube-system", PodName: "calico-node"}, ProcessInfo{Comm: "calico-node", ExePath: "/bin/calico-node"})
	if decision.Allowed || decision.Reason != "system_namespace" {
		t.Fatalf("decision = %+v, want denied system_namespace", decision)
	}
}

func TestCustomConfigStillDeniesSystemNamespace(t *testing.T) {
	p := New(Config{ExcludeNamespaces: []string{"sandbox"}})
	decision := p.Evaluate(&PodInfo{Namespace: "kube-system", PodName: "coredns"}, ProcessInfo{Comm: "coredns", ExePath: "/usr/bin/coredns"})
	if decision.Allowed || decision.Reason != "system_namespace" {
		t.Fatalf("decision = %+v, want denied system_namespace", decision)
	}
}

func TestDefaultPolicyDeniesNefiNamespace(t *testing.T) {
	p := New(Config{})
	decision := p.Evaluate(&PodInfo{Namespace: "nefi", PodName: "nefi-agent"}, ProcessInfo{Comm: "nefi-agent", ExePath: "/nefi-agent"})
	if decision.Allowed {
		t.Fatalf("nefi namespace should be denied")
	}
}

func TestDefaultPolicyDeniesUnresolvedProcess(t *testing.T) {
	p := New(Config{})
	decision := p.Evaluate(nil, ProcessInfo{Comm: "containerd", ExePath: "/usr/bin/containerd"})
	if decision.Allowed || decision.Reason != "unresolved_process" {
		t.Fatalf("decision = %+v, want denied unresolved_process", decision)
	}
}

func TestDefaultPolicyDeniesSystemProcessByName(t *testing.T) {
	p := New(Config{})
	decision := p.Evaluate(&PodInfo{Namespace: "app", PodName: "worker"}, ProcessInfo{Comm: "calico-node", ExePath: "/bin/calico-node"})
	if decision.Allowed || decision.Reason != "denied_process" {
		t.Fatalf("decision = %+v, want denied_process", decision)
	}
}

func TestNamespaceScopeOnlyAllowsSelectedNamespaces(t *testing.T) {
	p := New(Config{TraceScope: TraceScopeNamespaces, TraceNamespaces: []string{"prod"}})
	if !p.Allow(&PodInfo{Namespace: "prod", PodName: "api"}, ProcessInfo{Comm: "api"}) {
		t.Fatalf("prod should be allowed")
	}
	decision := p.Evaluate(&PodInfo{Namespace: "dev", PodName: "api"}, ProcessInfo{Comm: "api"})
	if decision.Allowed || decision.Reason != "namespace_not_selected" {
		t.Fatalf("decision = %+v, want namespace_not_selected", decision)
	}
}

func TestInvalidTraceScopeFailsClosed(t *testing.T) {
	p := New(Config{TraceScope: "everything"})
	decision := p.Evaluate(&PodInfo{Namespace: "prod", PodName: "api"}, ProcessInfo{Comm: "api"})
	if decision.Allowed || decision.Reason != "invalid_trace_scope" {
		t.Fatalf("decision = %+v, want invalid_trace_scope", decision)
	}
}
