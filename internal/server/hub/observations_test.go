package hub

import (
	"encoding/json"
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/aggregator"
)

func TestMarshalObservationStatsAndEvent(t *testing.T) {
	data, err := marshalStats([]aggregator.EndpointStat{{
		Namespace: "demo", PodName: "client", Protocol: "nats", Method: "OBSERVED",
		Path: "(observations)", ObservedCount: 9,
	}})
	if err != nil {
		t.Fatal(err)
	}
	var stats WsStats
	if err := json.Unmarshal(data, &stats); err != nil {
		t.Fatal(err)
	}
	if len(stats.Endpoints) != 1 || stats.Endpoints[0].ObservedCount != 9 || stats.Endpoints[0].Total != 0 || stats.Endpoints[0].Success != 0 {
		t.Fatalf("observation stats round trip: %+v", stats)
	}
	data, err = marshalEvent(&nefiv1.TraceEvent{
		SemanticProtocol: "nats", SemanticOperation: "PUBLISH", SemanticResource: "subject:orders",
		SemanticResult: uint32(model.SemanticResultObserved), SemanticStatus: "OBSERVED",
		SemanticAttributes: map[string]string{"command": "PUBLISH", "body": "secret"},
	})
	if err != nil {
		t.Fatal(err)
	}
	var event WsEvent
	if err := json.Unmarshal(data, &event); err != nil {
		t.Fatal(err)
	}
	if event.SemanticResult != uint32(model.SemanticResultObserved) || event.SemanticStatus != "OBSERVED" || event.SemanticAttributes["body"] != "" {
		t.Fatalf("observation event round trip: %+v", event)
	}
}
