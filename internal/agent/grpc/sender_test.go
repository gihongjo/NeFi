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

func TestQueueSizeUsesConfiguredBound(t *testing.T) {
	if got := queueSize(Options{QueueSize: 3}); got != 3 {
		t.Fatalf("queueSize() = %d, want 3", got)
	}
	if got := queueSize(Options{}); got != sendChanSize {
		t.Fatalf("queueSize() default = %d, want %d", got, sendChanSize)
	}
	if got := queueSize(Options{QueueSize: -1}); got != sendChanSize {
		t.Fatalf("queueSize() negative = %d, want %d", got, sendChanSize)
	}
}

func TestSenderSendsMetadataWithoutPayloadByDefault(t *testing.T) {
	counters := &agentmetrics.Counters{}
	ev := &model.DataEvent{
		TimestampNs: 123,
		PID:         42,
		FD:          7,
		MsgSize:     4,
		Protocol:    model.ProtoHTTP,
	}
	copy(ev.Msg[:], []byte("body"))
	s := &Sender{
		nodeName: "node-a",
		ch:       make(chan *nefiv1.TraceEvent, 1),
		metrics:  counters,
	}

	s.SendWithMetadata(ev, "default", "client", "default", "server", model.EndpointKindWorkload, EventMetadata{
		HTTPMethod:      "GET",
		HTTPPath:        "/api",
		HTTPStatus:      200,
		HTTPContentType: "application/json",
		LatencyNs:       10_000,
	})

	got := <-s.ch
	if len(got.Payload) != 0 {
		t.Fatalf("Payload length = %d, want 0", len(got.Payload))
	}
	if got.HttpMethod != "GET" || got.HttpPath != "/api" || got.HttpStatus != 200 ||
		got.HttpContentType != "application/json" || got.LatencyNs != 10_000 {
		t.Fatalf("metadata not propagated: %+v", got)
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
