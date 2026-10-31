package collector

import (
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/store"
)

func TestCollectorObservationCannotClaimCompletion(t *testing.T) {
	st := store.New(2)
	defer st.Close()
	svc := New(st, nil)
	svc.processTraceEvent(&nefiv1.TraceEvent{
		SemanticProtocol: "amqp", SemanticOperation: "PUBLISH", SemanticResource: "routing:orders",
		SemanticResult: uint32(model.SemanticResultObserved), SemanticStatus: "ACK", SemanticStatusCode: 200,
		SemanticAttributes: map[string]string{"method": "PUBLISH", "status": "ACK", "status_code": "200", "body": "secret"},
		LatencyNs:          999, Payload: []byte("secret"), HttpStatus: 200,
		GrpcPath: "/pkg.Service/Call", GrpcStreamId: 1, GrpcStatus: 0,
	})
	got := st.Recent(1)[0]
	if got.SemanticResult != uint32(model.SemanticResultObserved) || got.LatencyNs != 0 ||
		got.SemanticStatus != "OBSERVED" || got.SemanticStatusCode != 0 || len(got.Payload) != 0 ||
		got.HttpStatus != 0 || got.GrpcPath != "" || got.SemanticAttributes["status"] != "" ||
		got.SemanticAttributes["status_code"] != "" || got.SemanticAttributes["body"] != "" ||
		got.SemanticAttributes["method"] != "PUBLISH" {
		t.Fatalf("stored observation contract: %+v", got)
	}
}
