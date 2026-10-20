package grpc

import (
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	agentmetrics "github.com/gihongjo/nefi/internal/agent/metrics"
	"github.com/gihongjo/nefi/internal/model"
)

func TestSenderObservationCannotClaimCompletion(t *testing.T) {
	s := &Sender{ch: make(chan *nefiv1.TraceEvent, 1), metrics: &agentmetrics.Counters{}}
	ev := &model.DataEvent{Protocol: model.ProtoNATS, MsgSize: 6}
	copy(ev.Msg[:], "secret")
	s.SendWithMetadata(ev, "demo", "client", "demo", "broker", model.EndpointKindWorkload, EventMetadata{
		SemanticProtocol: "nats", SemanticOperation: "PUBLISH", SemanticResource: "subject:orders",
		SemanticResult: model.SemanticResultObserved, SemanticStatus: "OK", SemanticStatusCode: 200,
		SemanticAttributes: map[string]string{"command": "PUBLISH", "status": "OK", "body": "secret"},
		LatencyNs:          999, HTTPMethod: "GET", HTTPPath: "/", HTTPStatus: 200,
		GRPCPath: "/pkg.Service/Call", GRPCStreamID: 1, GRPCStatus: 0,
	})
	got := <-s.ch
	if got.SemanticResult != uint32(model.SemanticResultObserved) || got.LatencyNs != 0 ||
		got.SemanticStatus != "OBSERVED" || got.SemanticStatusCode != 0 || len(got.Payload) != 0 ||
		got.HttpStatus != 0 || got.GrpcPath != "" || got.SemanticAttributes["status"] != "" ||
		got.SemanticAttributes["body"] != "" || got.SemanticAttributes["command"] != "PUBLISH" {
		t.Fatalf("observation wire contract: %+v", got)
	}
}
