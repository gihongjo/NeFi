// Package workload defines Kubernetes workload identity metadata shared by
// server components that should not depend directly on Kubernetes clients.
package workload

// Identity is the owner workload identity for a Kubernetes pod.
type Identity struct {
	Namespace string
	Name      string
	Kind      string
}

// Resolver maps a pod name to its owner workload identity.
type Resolver interface {
	ResolveWorkload(namespace, podName string) (Identity, bool)
}
