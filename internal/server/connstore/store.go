package connstore

import (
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
	Key        EdgeKey
	SourceType string
	TargetType string
	LastSeen   time.Time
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

	localID, localKind := aggregator.LocalEndpointID(ev)
	remoteID, remoteKind := aggregator.RemoteEndpointID(ev)
	if localID == "" || remoteID == "" {
		return
	}

	var key EdgeKey
	sourceType, targetType := "", ""
	switch ev.ConnDirection {
	case DirectionLocalToRemote:
		key = EdgeKey{Src: localID, Dst: remoteID}
		sourceType, targetType = localKind, remoteKind
	case DirectionRemoteToLocal:
		key = EdgeKey{Src: remoteID, Dst: localID}
		sourceType, targetType = remoteKind, localKind
	default:
		return
	}

	now := time.Now()
	s.mu.Lock()
	s.edges[key] = Edge{Key: key, SourceType: sourceType, TargetType: targetType, LastSeen: now}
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

func namespaceFromID(id string) string {
	if ns, ok := aggregator.NamespaceFromEndpointID(id); ok {
		return ns
	}
	return ""
}
