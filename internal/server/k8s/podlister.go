// Package k8s는 nefi-server가 Kubernetes pod 목록을 주기적으로 조회하는 기능을 제공한다.
//
// nefi-server가 in-cluster에서 실행될 때 K8s API에서 전체 pod 목록을 가져와
// topology API에서 트래픽이 없는 pod도 노드로 표시할 수 있게 한다.
package k8s

import (
	"context"
	"fmt"
	"log"
	"sync"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
)

// PodInfo는 K8s pod의 기본 정보다.
type PodInfo struct {
	Namespace string
	Name      string
	Phase     string // "Running", "Pending", "Succeeded", "Failed", "Unknown"
	Labels    map[string]string
}

// ServiceInfo는 K8s Service의 selector 정보를 담는다.
type ServiceInfo struct {
	Namespace string
	Name      string
	Selector  map[string]string
}

// ServiceBackend는 Service selector가 가리키는 backend pod 관계다.
type ServiceBackend struct {
	ServiceNamespace string
	ServiceName      string
	BackendNamespace string
	BackendPod       string
}

// PodLister는 K8s API에서 pod/service 목록을 주기적으로 가져온다.
type PodLister struct {
	client   kubernetes.Interface
	pods     []PodInfo
	services []ServiceInfo
	mu       sync.RWMutex
}

// New는 in-cluster 설정으로 PodLister를 생성한다.
// K8s 클러스터 밖에서 실행되거나 RBAC 권한이 없으면 에러를 반환한다.
// 호출자는 에러를 graceful degradation으로 처리해야 한다.
func New() (*PodLister, error) {
	config, err := rest.InClusterConfig()
	if err != nil {
		return nil, fmt.Errorf("in-cluster config: %w", err)
	}
	client, err := kubernetes.NewForConfig(config)
	if err != nil {
		return nil, fmt.Errorf("k8s client: %w", err)
	}
	pl := &PodLister{client: client}
	if err := pl.refresh(); err != nil {
		return nil, fmt.Errorf("initial pod list: %w", err)
	}
	go pl.run(30 * time.Second)
	return pl, nil
}

// List는 지정한 네임스페이스의 Running 상태 pod 목록을 반환한다.
// namespace가 빈 문자열이면 모든 네임스페이스의 Running pod를 반환한다.
func (pl *PodLister) List(namespace string) []PodInfo {
	pl.mu.RLock()
	defer pl.mu.RUnlock()
	var out []PodInfo
	for _, p := range pl.pods {
		if namespace != "" && p.Namespace != namespace {
			continue
		}
		out = append(out, p)
	}
	return out
}

// Namespaces는 Running pod가 존재하는 네임스페이스 목록을 중복 없이 반환한다.
func (pl *PodLister) Namespaces() []string {
	pl.mu.RLock()
	defer pl.mu.RUnlock()
	seen := make(map[string]struct{})
	var out []string
	for _, p := range pl.pods {
		if _, ok := seen[p.Namespace]; !ok {
			seen[p.Namespace] = struct{}{}
			out = append(out, p.Namespace)
		}
	}
	return out
}

// ListNamespaces는 api.PodLister 인터페이스 호환용 메서드다.
func (pl *PodLister) ListNamespaces() []string {
	return pl.Namespaces()
}

// ListServiceBackends는 Service selector가 매칭하는 Running pod 관계를 반환한다.
// namespace가 빈 문자열이면 전체 namespace를 대상으로 한다.
func (pl *PodLister) ListServiceBackends(namespace string) []ServiceBackend {
	pl.mu.RLock()
	defer pl.mu.RUnlock()

	out := make([]ServiceBackend, 0)
	for _, svc := range pl.services {
		if namespace != "" && svc.Namespace != namespace {
			continue
		}
		if len(svc.Selector) == 0 {
			continue
		}
		for _, pod := range pl.pods {
			if pod.Namespace != svc.Namespace || pod.Phase != string(corev1.PodRunning) {
				continue
			}
			if !labelsMatch(svc.Selector, pod.Labels) {
				continue
			}
			out = append(out, ServiceBackend{
				ServiceNamespace: svc.Namespace,
				ServiceName:      svc.Name,
				BackendNamespace: pod.Namespace,
				BackendPod:       pod.Name,
			})
		}
	}
	return out
}

func (pl *PodLister) refresh() error {
	pods, err := pl.client.CoreV1().Pods("").List(context.Background(), metav1.ListOptions{})
	if err != nil {
		return err
	}
	services, err := pl.client.CoreV1().Services("").List(context.Background(), metav1.ListOptions{})
	if err != nil {
		return err
	}

	infos := make([]PodInfo, 0, len(pods.Items))
	for i := range pods.Items {
		pod := &pods.Items[i]
		infos = append(infos, PodInfo{
			Namespace: pod.Namespace,
			Name:      pod.Name,
			Phase:     string(pod.Status.Phase),
			Labels:    cloneStringMap(pod.Labels),
		})
	}
	svcInfos := make([]ServiceInfo, 0, len(services.Items))
	for i := range services.Items {
		svc := &services.Items[i]
		svcInfos = append(svcInfos, ServiceInfo{
			Namespace: svc.Namespace,
			Name:      svc.Name,
			Selector:  cloneStringMap(svc.Spec.Selector),
		})
	}

	pl.mu.Lock()
	pl.pods = infos
	pl.services = svcInfos
	pl.mu.Unlock()
	return nil
}

func (pl *PodLister) run(interval time.Duration) {
	t := time.NewTicker(interval)
	defer t.Stop()
	for range t.C {
		if err := pl.refresh(); err != nil {
			log.Printf("[k8s] pod refresh error: %v", err)
		}
	}
}

func labelsMatch(selector, labels map[string]string) bool {
	for key, want := range selector {
		if labels[key] != want {
			return false
		}
	}
	return true
}

func cloneStringMap(in map[string]string) map[string]string {
	if len(in) == 0 {
		return nil
	}
	out := make(map[string]string, len(in))
	for k, v := range in {
		out[k] = v
	}
	return out
}
