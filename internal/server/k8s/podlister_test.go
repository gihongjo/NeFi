package k8s

import (
	"testing"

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
