//go:build linux

package main

import (
	"testing"

	agentgrpc "github.com/gihongjo/nefi/internal/agent/grpc"
	"github.com/gihongjo/nefi/internal/model"
)

func TestNATSStandaloneObservationsAreNotCompletedTLSResults(t *testing.T) {
	for _, payload := range []string{"SUB orders 1\r\n", "MSG orders 1 2\r\nok\r\n", "PUB orders 2\r\nok\r\n"} {
		e := newSemanticEnricher()
		ev := dataEventWithPayload(model.ProtoNATS, 101, 3, 1000, []byte(payload))
		md := e.enrich(ev, "client")
		if md.SemanticResult != model.SemanticResultObserved || md.SemanticStatus != "OBSERVED" ||
			md.SemanticStatusCode != 0 || md.LatencyNs != 0 || md.SemanticAttributes["status"] != "" {
			t.Fatalf("standalone %q: %+v", payload, md)
		}
		if !hasSemanticTraceMetadata(md) || hasCompletedTLSMetadata(md) {
			t.Fatalf("standalone must be visible metadata but not completed TLS: %+v", md)
		}
	}
	if hasCompletedTLSMetadata(agentgrpc.EventMetadata{
		SemanticResult: model.SemanticResultObserved, HTTPMethod: "GET", HTTPPath: "/", HTTPStatus: 200,
	}) {
		t.Fatal("observation with contradictory HTTP metadata passed TLS completion gate")
	}
}
