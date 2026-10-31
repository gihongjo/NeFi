package metrics

import "sync/atomic"

type Counters struct {
	storeSubscriberDrops atomic.Uint64
	hubClientDrops       atomic.Uint64
}

type Snapshot struct {
	StoreSubscriberDrops uint64
	HubClientDrops       uint64
}

func New() *Counters {
	return &Counters{}
}

func (c *Counters) IncStoreSubscriberDrops() {
	if c != nil {
		c.storeSubscriberDrops.Add(1)
	}
}

func (c *Counters) IncHubClientDrops() {
	if c != nil {
		c.hubClientDrops.Add(1)
	}
}

func (c *Counters) Snapshot() Snapshot {
	if c == nil {
		return Snapshot{}
	}
	return Snapshot{
		StoreSubscriberDrops: c.storeSubscriberDrops.Load(),
		HubClientDrops:       c.hubClientDrops.Load(),
	}
}
