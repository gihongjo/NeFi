package connstore

import (
	"fmt"
	"sync"
	"time"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/server/aggregator"
)

const (
	DirectionLocalToRemote = 1
	DirectionRemoteToLocal = 2
	DefaultTTL             = 90 * time.Second
)

type EdgeKey struct {
	Src string
	Dst string
}

type Edge struct {
	Key      EdgeKey
	LastSeen time.Time
}

type Store struct {
	mu    sync.Mutex
	ttl   time.Duration
	edges map[EdgeKey]Edge
}

func New(ttl time.Duration) *Store {
	if ttl <= 0 {
		ttl = DefaultTTL
	}
	return &Store{
		ttl:   ttl,
		edges: make(map[EdgeKey]Edge),
	}
}

func (s *Store) AddHint(ev *nefiv1.TraceEvent) {
	if ev == nil || !ev.IsConnHint || ev.PodName == "" {
		return
	}

	localID := workloadID(ev.Namespace, ev.PodName)
	remoteID := remoteID(ev)
	if localID == "" || remoteID == "" {
		return
	}

	var key EdgeKey
	switch ev.ConnDirection {
	case DirectionLocalToRemote:
		key = EdgeKey{Src: localID, Dst: remoteID}
	case DirectionRemoteToLocal:
		key = EdgeKey{Src: remoteID, Dst: localID}
	default:
		return
	}

	now := time.Now()
	s.mu.Lock()
	s.edges[key] = Edge{Key: key, LastSeen: now}
	s.mu.Unlock()
}

func (s *Store) Snapshot(namespace string) []Edge {
	cutoff := time.Now().Add(-s.ttl)

	s.mu.Lock()
	defer s.mu.Unlock()

	result := make([]Edge, 0, len(s.edges))
	for k, edge := range s.edges {
		if edge.LastSeen.Before(cutoff) {
			delete(s.edges, k)
			continue
		}
		if namespace != "" && namespaceFromID(k.Src) != namespace && namespaceFromID(k.Dst) != namespace {
			continue
		}
		result = append(result, edge)
	}
	return result
}

func workloadID(ns, podName string) string {
	if podName == "" {
		return ""
	}
	workload := aggregator.WorkloadName(podName)
	if ns == "" {
		return workload
	}
	return ns + "/" + workload
}

func remoteID(ev *nefiv1.TraceEvent) string {
	if ev.RemotePod != "" {
		return workloadID(ev.RemoteNs, ev.RemotePod)
	}
	if ev.RemoteIp == 0 {
		return ""
	}
	return fmt.Sprintf("%d.%d.%d.%d",
		(ev.RemoteIp>>24)&0xff, (ev.RemoteIp>>16)&0xff,
		(ev.RemoteIp>>8)&0xff, ev.RemoteIp&0xff)
}

func namespaceFromID(id string) string {
	for i, c := range id {
		if c == '/' {
			return id[:i]
		}
	}
	return ""
}
