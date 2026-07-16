package collector

import (
	"sync"
	"time"
)

const (
	grpcPeerTTL             = 30 * time.Second
	grpcPeerCleanupInterval = 10 * time.Second
)

// grpcPeerKey identifies a server-side stream whose response lacks a remote
// workload. HTTP/2 stream IDs are connection-local, so the server workload is
// included and ambiguous observations are rejected.
type grpcPeerKey struct {
	ServerNs       string
	ServerWorkload string
	StreamID       uint32
}

type grpcPeerEntry struct {
	clientNs       string
	clientWorkload string
	ambiguous      bool
	expiresAt      time.Time
}

type grpcPeerTracker struct {
	mu          sync.Mutex
	entries     map[grpcPeerKey]grpcPeerEntry
	lastCleanup time.Time
}

func newGRPCPeerTracker() *grpcPeerTracker {
	return &grpcPeerTracker{
		entries:     make(map[grpcPeerKey]grpcPeerEntry),
		lastCleanup: time.Now(),
	}
}

func (t *grpcPeerTracker) set(key grpcPeerKey, clientNs, clientWorkload string) {
	if key.ServerNs == "" || key.ServerWorkload == "" || key.StreamID == 0 ||
		clientNs == "" || clientWorkload == "" {
		return
	}

	now := time.Now()
	t.mu.Lock()
	defer t.mu.Unlock()
	t.cleanupExpiredLocked(now)

	existing, ok := t.entries[key]
	if ok && now.Before(existing.expiresAt) {
		if existing.ambiguous || existing.clientNs != clientNs || existing.clientWorkload != clientWorkload {
			existing.ambiguous = true
			existing.expiresAt = now.Add(grpcPeerTTL)
			t.entries[key] = existing
			return
		}
	}

	t.entries[key] = grpcPeerEntry{
		clientNs:       clientNs,
		clientWorkload: clientWorkload,
		expiresAt:      now.Add(grpcPeerTTL),
	}
}

func (t *grpcPeerTracker) get(key grpcPeerKey) (clientNs, clientWorkload string, ok bool) {
	if key.ServerNs == "" || key.ServerWorkload == "" || key.StreamID == 0 {
		return "", "", false
	}

	now := time.Now()
	t.mu.Lock()
	defer t.mu.Unlock()

	entry, exists := t.entries[key]
	if !exists {
		return "", "", false
	}
	if !now.Before(entry.expiresAt) {
		delete(t.entries, key)
		return "", "", false
	}
	if entry.ambiguous || entry.clientNs == "" || entry.clientWorkload == "" {
		return "", "", false
	}
	return entry.clientNs, entry.clientWorkload, true
}

func (t *grpcPeerTracker) cleanupExpiredLocked(now time.Time) {
	if now.Sub(t.lastCleanup) < grpcPeerCleanupInterval {
		return
	}
	for key, entry := range t.entries {
		if !now.Before(entry.expiresAt) {
			delete(t.entries, key)
		}
	}
	t.lastCleanup = now
}
