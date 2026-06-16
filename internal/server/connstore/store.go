package connstore

import (
	"sync"
	"time"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/aggregator"
	"github.com/gihongjo/nefi/internal/workload"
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
	Key                EdgeKey
	SourceType         string
	TargetType         string
	SourceWorkloadKind string
	TargetWorkloadKind string
	LastSeen           time.Time
}

type Store struct {
	mu       sync.Mutex
	ttl      time.Duration
	edges    map[EdgeKey]Edge
	resolver workload.Resolver
}

func New(ttl time.Duration) *Store {
	return NewWithResolver(ttl, nil)
}

func NewWithResolver(ttl time.Duration, resolver workload.Resolver) *Store {
	if ttl <= 0 {
		ttl = DefaultTTL
	}
	return &Store{
		ttl:      ttl,
		edges:    make(map[EdgeKey]Edge),
		resolver: resolver,
	}
}

func (s *Store) AddHint(ev *nefiv1.TraceEvent) {
	if ev == nil || !ev.IsConnHint || ev.PodName == "" {
		return
	}

	localID, localKind := aggregator.LocalEndpointIDWithResolver(ev, s.resolver)
	remoteID, remoteKind := aggregator.RemoteEndpointIDWithResolver(ev, s.resolver)
	if localID == "" || remoteID == "" {
		return
	}
	localWorkloadKind := workloadKindFor(ev.Namespace, ev.PodName, localKind, s.resolver)
	remoteWorkloadKind := workloadKindFor(ev.RemoteNs, ev.RemotePod, remoteKind, s.resolver)

	var key EdgeKey
	sourceType, targetType := "", ""
	sourceWorkloadKind, targetWorkloadKind := "", ""
	switch ev.ConnDirection {
	case DirectionLocalToRemote:
		key = EdgeKey{Src: localID, Dst: remoteID}
		sourceType, targetType = localKind, remoteKind
		sourceWorkloadKind, targetWorkloadKind = localWorkloadKind, remoteWorkloadKind
	case DirectionRemoteToLocal:
		key = EdgeKey{Src: remoteID, Dst: localID}
		sourceType, targetType = remoteKind, localKind
		sourceWorkloadKind, targetWorkloadKind = remoteWorkloadKind, localWorkloadKind
	default:
		return
	}

	now := time.Now()
	s.mu.Lock()
	s.edges[key] = Edge{
		Key:                key,
		SourceType:         sourceType,
		TargetType:         targetType,
		SourceWorkloadKind: sourceWorkloadKind,
		TargetWorkloadKind: targetWorkloadKind,
		LastSeen:           now,
	}
	s.mu.Unlock()
}

func workloadKindFor(namespace, podName, endpointKind string, resolver workload.Resolver) string {
	if endpointKind != model.EndpointKindWorkload || resolver == nil || namespace == "" || podName == "" {
		return ""
	}
	identity, ok := resolver.ResolveWorkload(namespace, podName)
	if !ok {
		return ""
	}
	return identity.Kind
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
