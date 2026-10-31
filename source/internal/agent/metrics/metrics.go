package metrics

import "sync/atomic"

type Counters struct {
	eventsRead        atomic.Uint64
	eventsFiltered    atomic.Uint64
	eventsEnqueued    atomic.Uint64
	eventsDropped     atomic.Uint64
	eventsSent        atomic.Uint64
	connHintsEnqueued atomic.Uint64
	connHintsDropped  atomic.Uint64
	connHintsSent     atomic.Uint64
	telemetryEnqueued atomic.Uint64
	telemetryDropped  atomic.Uint64
	telemetrySent     atomic.Uint64
}

type Snapshot struct {
	EventsRead        uint64
	EventsFiltered    uint64
	EventsEnqueued    uint64
	EventsDropped     uint64
	EventsSent        uint64
	ConnHintsEnqueued uint64
	ConnHintsDropped  uint64
	ConnHintsSent     uint64
	TelemetryEnqueued uint64
	TelemetryDropped  uint64
	TelemetrySent     uint64
}

func (c *Counters) IncEventsRead() {
	if c != nil {
		c.eventsRead.Add(1)
	}
}

func (c *Counters) IncEventsFiltered() {
	if c != nil {
		c.eventsFiltered.Add(1)
	}
}

func (c *Counters) IncEventsEnqueued() {
	if c != nil {
		c.eventsEnqueued.Add(1)
	}
}

func (c *Counters) IncEventsDropped() {
	if c != nil {
		c.eventsDropped.Add(1)
	}
}

func (c *Counters) IncEventsSent() {
	if c != nil {
		c.eventsSent.Add(1)
	}
}

func (c *Counters) IncConnHintsEnqueued() {
	if c != nil {
		c.connHintsEnqueued.Add(1)
	}
}

func (c *Counters) IncConnHintsDropped() {
	if c != nil {
		c.connHintsDropped.Add(1)
	}
}

func (c *Counters) IncConnHintsSent() {
	if c != nil {
		c.connHintsSent.Add(1)
	}
}

func (c *Counters) IncTelemetryEnqueued() {
	if c != nil {
		c.telemetryEnqueued.Add(1)
	}
}

func (c *Counters) IncTelemetryDropped() {
	if c != nil {
		c.telemetryDropped.Add(1)
	}
}

func (c *Counters) IncTelemetrySent() {
	if c != nil {
		c.telemetrySent.Add(1)
	}
}

func (c *Counters) Snapshot() Snapshot {
	if c == nil {
		return Snapshot{}
	}
	return Snapshot{
		EventsRead:        c.eventsRead.Load(),
		EventsFiltered:    c.eventsFiltered.Load(),
		EventsEnqueued:    c.eventsEnqueued.Load(),
		EventsDropped:     c.eventsDropped.Load(),
		EventsSent:        c.eventsSent.Load(),
		ConnHintsEnqueued: c.connHintsEnqueued.Load(),
		ConnHintsDropped:  c.connHintsDropped.Load(),
		ConnHintsSent:     c.connHintsSent.Load(),
		TelemetryEnqueued: c.telemetryEnqueued.Load(),
		TelemetryDropped:  c.telemetryDropped.Load(),
		TelemetrySent:     c.telemetrySent.Load(),
	}
}
