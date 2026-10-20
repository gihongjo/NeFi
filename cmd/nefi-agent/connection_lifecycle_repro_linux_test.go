//go:build linux && nefi_lifecycle_repro

package main

import (
	"testing"

	"github.com/gihongjo/nefi/internal/model"
)

// These opt-in regression cases describe required behavior, not accepted bugs.
// Remove the extra build tag when connection identity is carried by capture.
func TestReproAMQPNewSocketMustNotInheritConfirmMode(t *testing.T) {
	for _, peer := range []string{"10.0.0.1", "10.0.0.2"} {
		t.Run(peer, func(t *testing.T) { reproAMQPNewSocketConfirmMode(t, peer) })
	}
}

func reproAMQPNewSocketConfirmMode(t *testing.T, peer string) {
	e := newSemanticEnricher()
	const pod = "amqp-client"
	selectEvent := dataEventWithPayload(model.ProtoAMQP, 100, 10, 100, amqpSemanticConfirmSelectFrame(1))
	selectEvent.SetRemoteAddress("10.0.0.1")
	e.enrich(selectEvent, pod)
	// The old socket closes without an AMQP close frame. A new socket to a
	// broker reuses the same PID/FD/channel; capture has no generation.
	newSocket := dataEventWithPayload(model.ProtoAMQP, 100, 10, 200, amqpSemanticPublishFrame("events", "new.connection"))
	newSocket.SetRemoteAddress(peer)
	got := e.enrich(newSocket, pod)
	if got.SemanticResult != model.SemanticResultObserved {
		t.Fatalf("new non-confirm socket inherited old mode: result=%d, want observed=%d; pending=%d",
			got.SemanticResult, model.SemanticResultObserved, len(e.amqpCache))
	}
}

func TestReproAMQPNewSocketAckMustNotCompleteOldPublish(t *testing.T) {
	for _, peer := range []string{"10.0.0.1", "10.0.0.2"} {
		t.Run(peer, func(t *testing.T) { reproAMQPNewSocketAck(t, peer) })
	}
}

func reproAMQPNewSocketAck(t *testing.T, peer string) {
	e := newSemanticEnricher()
	const pod = "amqp-client"
	selectEvent := dataEventWithPayload(model.ProtoAMQP, 100, 10, 100, amqpSemanticConfirmSelectFrame(1))
	selectEvent.SetRemoteAddress("10.0.0.1")
	e.enrich(selectEvent, pod)
	oldPublish := dataEventWithPayload(model.ProtoAMQP, 100, 10, 200, amqpSemanticPublishFrame("events", "old.connection"))
	oldPublish.SetRemoteAddress("10.0.0.1")
	e.enrich(oldPublish, pod)
	// Close/reconnect is not delivered to userspace. The next capture starts
	// at another socket's ACK (its setup/publish was not captured).
	newAck := dataEventWithPayload(model.ProtoAMQP, 100, 10, 500, amqpSemanticAckFrame(1, 1, false))
	newAck.Direction = 1
	newAck.SetRemoteAddress(peer)
	got := e.enrich(newAck, pod)
	if got.SemanticResult != model.SemanticResultUnknown || got.LatencyNs != 0 {
		t.Fatalf("new socket ACK completed old request: result=%d resource=%q latency_ns=%d",
			got.SemanticResult, got.SemanticResource, got.LatencyNs)
	}
}
