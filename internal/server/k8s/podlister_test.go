package k8s

import (
	"testing"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes/fake"
)

func TestListServiceBackendsMatchesRunningPodsBySelector(t *testing.T) {
	pl := &PodLister{client: fake.NewSimpleClientset(
		&corev1.Service{
			ObjectMeta: metav1.ObjectMeta{Namespace: "nefi-demo", Name: "grpcbin"},
			Spec: corev1.ServiceSpec{
				Selector: map[string]string{"app": "grpcbin"},
			},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "nefi-demo",
				Name:      "grpcbin-66ddd45bbd-sz2bm",
				Labels:    map[string]string{"app": "grpcbin"},
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "nefi-demo",
				Name:      "grpcbin-old",
				Labels:    map[string]string{"app": "grpcbin"},
			},
			Status: corev1.PodStatus{Phase: corev1.PodSucceeded},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "nefi-demo",
				Name:      "payments-7554799f55-cww9d",
				Labels:    map[string]string{"app": "payments"},
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
	)}

	if err := pl.refresh(); err != nil {
		t.Fatalf("refresh: %v", err)
	}
	backends := pl.ListServiceBackends("nefi-demo")
	if len(backends) != 1 {
		t.Fatalf("backends = %d, want 1: %+v", len(backends), backends)
	}
	got := backends[0]
	if got.ServiceNamespace != "nefi-demo" || got.ServiceName != "grpcbin" ||
		got.BackendNamespace != "nefi-demo" || got.BackendPod != "grpcbin-66ddd45bbd-sz2bm" {
		t.Fatalf("backend = %+v", got)
	}
}

func TestRefreshResolvesWorkloadIdentityFromOwnerReferences(t *testing.T) {
	pl := &PodLister{client: fake.NewSimpleClientset(
		&appsv1.ReplicaSet{
			ObjectMeta: metav1.ObjectMeta{
				Namespace:       "shop",
				Name:            "checkout-66ddd45bbd",
				OwnerReferences: []metav1.OwnerReference{testControllerOwner("apps/v1", "Deployment", "checkout")},
			},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "shop",
				Name:      "checkout-66ddd45bbd-sz2bm",
				Labels:    map[string]string{"app": "checkout"},
				OwnerReferences: []metav1.OwnerReference{
					testControllerOwner("apps/v1", "ReplicaSet", "checkout-66ddd45bbd"),
				},
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "shop",
				Name:      "report-28793654-abcde",
				OwnerReferences: []metav1.OwnerReference{
					testControllerOwner("batch/v1", "Job", "report-28793654"),
				},
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "shop",
				Name:      "worker-1",
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "shop",
				Name:      "db-0",
				OwnerReferences: []metav1.OwnerReference{
					testControllerOwner("apps/v1", "StatefulSet", "db"),
				},
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
		&corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Namespace: "shop",
				Name:      "node-agent-b72qm",
				OwnerReferences: []metav1.OwnerReference{
					testControllerOwner("apps/v1", "DaemonSet", "node-agent"),
				},
			},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		},
		&corev1.Service{
			ObjectMeta: metav1.ObjectMeta{Namespace: "shop", Name: "checkout"},
			Spec: corev1.ServiceSpec{
				Selector: map[string]string{"app": "checkout"},
			},
		},
	)}

	if err := pl.refresh(); err != nil {
		t.Fatalf("refresh: %v", err)
	}

	assertWorkload := func(podName, wantName, wantKind string) {
		t.Helper()
		identity, ok := pl.ResolveWorkload("shop", podName)
		if !ok {
			t.Fatalf("ResolveWorkload(%q) returned false", podName)
		}
		if identity.Namespace != "shop" || identity.Name != wantName || identity.Kind != wantKind {
			t.Fatalf("ResolveWorkload(%q) = %+v, want shop/%s %s", podName, identity, wantName, wantKind)
		}
	}

	assertWorkload("checkout-66ddd45bbd-sz2bm", "checkout", "Deployment")
	assertWorkload("report-28793654-abcde", "report-28793654", "Job")
	assertWorkload("worker-1", "worker-1", "Pod")
	assertWorkload("db-0", "db", "StatefulSet")
	assertWorkload("node-agent-b72qm", "node-agent", "DaemonSet")

	backends := pl.ListServiceBackends("shop")
	if len(backends) != 1 {
		t.Fatalf("backends = %d, want 1: %+v", len(backends), backends)
	}
	if backends[0].BackendWorkload != "checkout" || backends[0].BackendKind != "Deployment" {
		t.Fatalf("backend workload = %s/%s, want checkout/Deployment", backends[0].BackendWorkload, backends[0].BackendKind)
	}
}

func testControllerOwner(apiVersion, kind, name string) metav1.OwnerReference {
	controller := true
	return metav1.OwnerReference{
		APIVersion: apiVersion,
		Kind:       kind,
		Name:       name,
		Controller: &controller,
	}
}
