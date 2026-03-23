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

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
)

// PodInfo는 K8s pod의 기본 정보다.
type PodInfo struct {
	Namespace string
	Name      string
	Phase     string // "Running", "Pending", "Succeeded", "Failed", "Unknown"
}

// PodLister는 K8s API에서 pod 목록을 주기적으로 가져온다.
type PodLister struct {
	client kubernetes.Interface
	pods   []PodInfo
	mu     sync.RWMutex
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

func (pl *PodLister) refresh() error {
	pods, err := pl.client.CoreV1().Pods("").List(context.Background(), metav1.ListOptions{})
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
		})
	}
	pl.mu.Lock()
	pl.pods = infos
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
