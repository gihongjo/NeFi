package grpc

import (
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	agentmetrics "github.com/gihongjo/nefi/internal/agent/metrics"
	"github.com/gihongjo/nefi/internal/model"
)

func TestSenderCountsQueueDropsByMessageType(t *testing.T) {
	counters := &agentmetrics.Counters{}
	s := &Sender{
		nodeName: "node-a",
		ch:       make(chan *nefiv1.TraceEvent, 1),
		metrics:  counters,
	}

	s.Send(&model.DataEvent{}, "default", "client", "", "", "")
	s.Send(&model.DataEvent{}, "default", "client", "", "", "")

	snapshot := counters.Snapshot()
	if snapshot.EventsEnqueued != 1 || snapshot.EventsDropped != 1 {
		t.Fatalf("event counters = enqueued=%d dropped=%d, want 1/1",
			snapshot.EventsEnqueued, snapshot.EventsDropped)
	}
}

func TestSenderCountsSentByMessageType(t *testing.T) {
	counters := &agentmetrics.Counters{}
	s := &Sender{metrics: counters}

	s.recordSent(&nefiv1.TraceEvent{})
	s.recordSent(&nefiv1.TraceEvent{IsConnHint: true})
	s.recordSent(&nefiv1.TraceEvent{AgentTelemetry: &nefiv1.AgentTelemetry{EventsRead: 1}})

	snapshot := counters.Snapshot()
	if snapshot.EventsSent != 1 || snapshot.ConnHintsSent != 1 || snapshot.TelemetrySent != 1 {
		t.Fatalf("sent counters = events=%d hints=%d telemetry=%d, want 1/1/1",
			snapshot.EventsSent, snapshot.ConnHintsSent, snapshot.TelemetrySent)
	}
}

func TestSenderCountsStreamSendFailureAsDrop(t *testing.T) {
	counters := &agentmetrics.Counters{}
	s := &Sender{metrics: counters}

	s.recordDropped(&nefiv1.TraceEvent{})
	s.recordDropped(&nefiv1.TraceEvent{IsConnHint: true})
	s.recordDropped(&nefiv1.TraceEvent{AgentTelemetry: &nefiv1.AgentTelemetry{EventsRead: 1}})

	snapshot := counters.Snapshot()
	if snapshot.EventsDropped != 1 || snapshot.ConnHintsDropped != 1 || snapshot.TelemetryDropped != 1 {
		t.Fatalf("drop counters = events=%d hints=%d telemetry=%d, want 1/1/1",
			snapshot.EventsDropped, snapshot.ConnHintsDropped, snapshot.TelemetryDropped)
	}
}
