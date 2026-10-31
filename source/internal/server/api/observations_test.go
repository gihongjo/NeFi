package api

import (
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/aggregator"
	"github.com/gihongjo/nefi/internal/server/connstore"
	"github.com/gin-gonic/gin"
)

func TestProtocolObservationAPI(t *testing.T) {
	ev := &nefiv1.TraceEvent{
		Namespace: "demo", PodName: "client", RemoteNs: "demo", RemotePod: "broker",
		RemoteKind: model.EndpointKindWorkload, Direction: 0,
		SemanticProtocol: "nats", SemanticOperation: "PUBLISH", SemanticResource: "subject:orders",
		SemanticResult: uint32(model.SemanticResultObserved), LatencyNs: 99_000_000,
	}
	s := &fakeStore{events: []*nefiv1.TraceEvent{ev}}
	a := aggregator.New(s)
	defer a.Close()
	deadline := time.Now().Add(time.Second)
	for len(a.Snapshot(60)) == 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	r := gin.New()
	New(s, a, nil, nil).Register(r)
	w := httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest("GET", "/api/v1/topology", nil))
	var topology topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &topology); err != nil {
		t.Fatal(err)
	}
	if w.Code != 200 || len(topology.Edges) != 1 {
		t.Fatalf("topology: %d %s", w.Code, w.Body)
	}
	e := topology.Edges[0]
	if e.Source != "demo/client" || e.Target != "demo/broker" || e.Kind != edgeKindProtocolObservation ||
		e.HasSemanticMetrics || !e.ObservedOnly || e.Total != 0 || e.SemanticCount != 0 ||
		e.ObservedCount != 1 || e.ObservedProtocolCounts["nats"] != 1 || e.MethodCount != 0 ||
		e.AvgLatencyMs != 0 || len(e.ObservationSummaries) != 1 || e.ObservationSummaries[0].Operation != "PUBLISH" {
		t.Fatalf("observation edge: %+v", e)
	}
	// Neither a raw scan nor a protocol-filtered scan may infer latency from an observation.
	for _, filter := range []string{"", "&protocol=nats", "&protocol=tcp"} {
		w = httptest.NewRecorder()
		r.ServeHTTP(w, httptest.NewRequest("GET", "/api/v1/topology/edge/latency?src=demo/client&dst=demo/broker"+filter, nil))
		var latency edgeLatencyResponse
		if err := json.Unmarshal(w.Body.Bytes(), &latency); err != nil {
			t.Fatal(err)
		}
		if w.Code != 200 || latency.MatchedEvents != 0 || latency.SampleCount != 0 || len(latency.Methods) != 0 || len(latency.Timeseries) != 0 {
			t.Fatalf("observation leaked into latency %q: %+v", filter, latency)
		}
	}
}

func TestObservationMergedWithConfirmedAndTCP(t *testing.T) {
	for _, confirmed := range []bool{false, true} {
		t.Run(map[bool]string{false: "observed-tcp", true: "observed-confirmed-tcp"}[confirmed], func(t *testing.T) {
			observation := &nefiv1.TraceEvent{
				Namespace: "demo", PodName: "client", RemoteNs: "demo", RemotePod: "broker",
				RemoteKind: model.EndpointKindWorkload, Direction: 0,
				SemanticProtocol: "nats", SemanticOperation: "PUBLISH", SemanticResource: "subject:orders",
				SemanticResult: uint32(model.SemanticResultObserved), LatencyNs: 99_000_000,
			}
			s := &fakeStore{events: []*nefiv1.TraceEvent{observation}}
			if confirmed {
				s.events = append(s.events, &nefiv1.TraceEvent{
					Namespace: "demo", PodName: "client", RemoteNs: "demo", RemotePod: "broker", Direction: 1,
					RemoteKind: model.EndpointKindWorkload, SemanticProtocol: "amqp", SemanticOperation: "PUBLISH",
					SemanticResource: "routing:orders", SemanticResult: uint32(model.SemanticResultSuccess), LatencyNs: 2_000_000,
				})
			}
			a := aggregator.New(s)
			defer a.Close()
			deadline := time.Now().Add(time.Second)
			for len(a.Snapshot(60)) < len(s.events) && time.Now().Before(deadline) {
				time.Sleep(time.Millisecond)
			}
			conns := connstore.New(time.Minute)
			conns.AddHint(&nefiv1.TraceEvent{
				IsConnHint: true, Namespace: "demo", PodName: "client", RemoteNs: "demo", RemotePod: "broker",
				ConnDirection: connstore.DirectionLocalToRemote,
			})
			r := gin.New()
			New(s, a, conns, nil).Register(r)
			w := httptest.NewRecorder()
			r.ServeHTTP(w, httptest.NewRequest("GET", "/api/v1/topology?namespace=demo", nil))
			var topology topoResponse
			if err := json.Unmarshal(w.Body.Bytes(), &topology); err != nil {
				t.Fatal(err)
			}
			if len(topology.Edges) != 1 {
				t.Fatalf("merged edges: %+v", topology.Edges)
			}
			e := topology.Edges[0]
			if e.ObservedBy != edgeObservedByBoth || e.ObservedCount != 1 || e.TCPHintCount != 1 || e.HasSemanticMetrics != confirmed {
				t.Fatalf("merged sources: %+v", e)
			}
			if confirmed && (e.Kind != edgeKindTrafficMetric || e.Total != 1 || e.Success != 1 || e.SemanticCount != 1 || e.AvgLatencyMs != 2 || len(e.ConfirmedProtocols) != 1 || e.ConfirmedProtocols[0] != "amqp") {
				t.Fatalf("confirmed metrics changed by observation: %+v", e)
			}
			if !confirmed && (e.Kind != edgeKindProtocolObservation || e.Total != 0 || e.AvgLatencyMs != 0) {
				t.Fatalf("observed TCP became metric: %+v", e)
			}
			w = httptest.NewRecorder()
			r.ServeHTTP(w, httptest.NewRequest("GET", "/api/v1/namespaces", nil))
			var namespaces namespacesResponse
			if err := json.Unmarshal(w.Body.Bytes(), &namespaces); err != nil {
				t.Fatal(err)
			}
			found := false
			for _, item := range namespaces.Items {
				if item.Namespace != "demo" {
					continue
				}
				for _, source := range item.Sources {
					if source == namespaceSourceProtocolObservation {
						found = true
					}
				}
			}
			if !found {
				t.Fatalf("observation namespace source missing: %+v", namespaces)
			}
		})
	}
}
