package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"
	"time"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/agentstate"
	"github.com/gihongjo/nefi/internal/server/aggregator"
	"github.com/gihongjo/nefi/internal/server/connstore"
	serverk8s "github.com/gihongjo/nefi/internal/server/k8s"
	servermetrics "github.com/gihongjo/nefi/internal/server/metrics"
	"github.com/gihongjo/nefi/internal/server/store"
	"github.com/gin-gonic/gin"
)

func init() {
	gin.SetMode(gin.TestMode)
}

// fakeStore는 테스트용 Store 스텁이다.
type fakeStore struct {
	events []*nefiv1.TraceEvent
}

func (f *fakeStore) Add(ev *nefiv1.TraceEvent) { f.events = append(f.events, ev) }
func (f *fakeStore) Subscribe() <-chan *nefiv1.TraceEvent {
	ch := make(chan *nefiv1.TraceEvent, len(f.events)+1)
	for _, ev := range f.events {
		ch <- ev
	}
	return ch
}
func (f *fakeStore) Unsubscribe(_ <-chan *nefiv1.TraceEvent) {}
func (f *fakeStore) Recent(n int) []*nefiv1.TraceEvent {
	if n >= len(f.events) {
		return f.events
	}
	return f.events[len(f.events)-n:]
}
func (f *fakeStore) RecentFiltered(n int, namespace string) []*nefiv1.TraceEvent {
	if namespace == "" {
		return f.Recent(n)
	}
	var filtered []*nefiv1.TraceEvent
	for _, ev := range f.events {
		if ev.Namespace == namespace {
			filtered = append(filtered, ev)
		}
	}
	if n >= len(filtered) {
		return filtered
	}
	return filtered[len(filtered)-n:]
}
func (f *fakeStore) Close() {}

var _ store.Store = (*fakeStore)(nil)

type fakePodLister struct {
	namespaces []string
	backends   []serverk8s.ServiceBackend
}

func (f *fakePodLister) ListNamespaces() []string {
	return f.namespaces
}

func (f *fakePodLister) ListServiceBackends(namespace string) []serverk8s.ServiceBackend {
	if namespace == "" {
		return f.backends
	}
	out := make([]serverk8s.ServiceBackend, 0, len(f.backends))
	for _, backend := range f.backends {
		if backend.ServiceNamespace == namespace || backend.BackendNamespace == namespace {
			out = append(out, backend)
		}
	}
	return out
}

type fakeAgentLister struct {
	agents []agentstate.Status
}

func (f fakeAgentLister) Snapshot() []agentstate.Status {
	return f.agents
}

func newRouter(s store.Store) *gin.Engine {
	agg := aggregator.New(s)
	h := New(s, agg, nil, nil) // pods=nil: K8s 없는 테스트 환경
	r := gin.New()
	h.Register(r)
	return r
}

func newRouterWithMetadata(s store.Store, pods PodLister) *gin.Engine {
	agg := aggregator.New(s)
	h := New(s, agg, nil, pods)
	r := gin.New()
	h.Register(r)
	return r
}

func newRouterWithConns(s store.Store, conns *connstore.Store) *gin.Engine {
	agg := aggregator.New(s)
	h := New(s, agg, conns, nil)
	r := gin.New()
	h.Register(r)
	return r
}

func newRouterWithConnsAndMetadata(s store.Store, conns *connstore.Store, pods PodLister) *gin.Engine {
	agg := aggregator.New(s)
	h := New(s, agg, conns, pods)
	r := gin.New()
	h.Register(r)
	return r
}

func newRouterWithAgents(s store.Store, agents AgentLister) *gin.Engine {
	agg := aggregator.New(s)
	h := New(s, agg, nil, nil, agents)
	r := gin.New()
	h.Register(r)
	return r
}

func newRouterWithAgentsAndMetrics(s store.Store, agents AgentLister, metrics *servermetrics.Counters) *gin.Engine {
	agg := aggregator.New(s)
	h := NewWithMetrics(s, agg, nil, nil, metrics, agents)
	r := gin.New()
	h.Register(r)
	return r
}

func TestGetAgents(t *testing.T) {
	now := time.Unix(1234, 0)
	r := newRouterWithAgents(&fakeStore{}, fakeAgentLister{agents: []agentstate.Status{
		{
			ID:          "stream-1",
			NodeName:    "node-a",
			PeerAddr:    "10.0.0.1:12345",
			Connected:   true,
			ConnectedAt: now,
			LastSeen:    now.Add(2 * time.Second),
			Received:    42,
		},
		{
			ID:             "stream-2",
			NodeName:       "node-b",
			PeerAddr:       "10.0.0.2:12345",
			Connected:      false,
			ConnectedAt:    now,
			LastSeen:       now.Add(1 * time.Second),
			DisconnectedAt: now.Add(3 * time.Second),
			Received:       7,
		},
	}})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/agents", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp agentsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if resp.Connected != 1 || resp.Total != 2 {
		t.Fatalf("summary: got connected=%d total=%d, want 1/2", resp.Connected, resp.Total)
	}
	if resp.Agents[0].NodeName != "node-a" || !resp.Agents[0].Connected || resp.Agents[0].Received != 42 {
		t.Fatalf("first agent mismatch: %#v", resp.Agents[0])
	}
	if resp.Agents[1].DisconnectedAt != now.Add(3*time.Second).Unix() {
		t.Fatalf("disconnected_at: got %d", resp.Agents[1].DisconnectedAt)
	}
}

func TestGetAgentsIncludesTelemetryAndServerMetrics(t *testing.T) {
	metrics := servermetrics.New()
	metrics.IncStoreSubscriberDrops()
	metrics.IncHubClientDrops()

	r := newRouterWithAgentsAndMetrics(&fakeStore{}, fakeAgentLister{agents: []agentstate.Status{
		{
			ID:             "stream-1",
			NodeName:       "node-a",
			Connected:      true,
			Received:       10,
			ConnHints:      3,
			TelemetryCount: 1,
			Telemetry: agentstate.Telemetry{
				EventsRead:                  20,
				EventsFiltered:              2,
				EventsEnqueued:              9,
				EventsDropped:               1,
				EventsSent:                  8,
				ConnHintsSent:               3,
				ConnHintsDropped:            1,
				TelemetrySent:               4,
				ResolverLastSuccessUnix:     123,
				ResolverLastError:           "temporary error",
				CreatedAtUnix:               456,
				BPFMainEventsSubmitted:      11,
				BPFMainRingbufReserveFailed: 1,
				BPFGRPCEventsSubmitted:      5,
				BPFGRPCRingbufReserveFailed: 2,
				BPFStatsLastError:           "stats read failed",
				GRPCUprobeAttached:          3,
				GRPCUprobeFailed:            1,
				GRPCUprobeRetryPending:      1,
			},
		},
	}}, metrics)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/agents", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp agentsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if resp.Server == nil || resp.Server.StoreSubscriberDrops != 1 || resp.Server.HubClientDrops != 1 {
		t.Fatalf("server metrics: %#v", resp.Server)
	}
	if len(resp.Agents) != 1 {
		t.Fatalf("agents: got %d, want 1", len(resp.Agents))
	}
	agent := resp.Agents[0]
	if agent.ConnHints != 3 || agent.TelemetryCount != 1 {
		t.Fatalf("agent counters: %#v", agent)
	}
	if agent.Telemetry == nil {
		t.Fatalf("telemetry should be present")
	}
	if agent.Telemetry.EventsRead != 20 || agent.Telemetry.EventsDropped != 1 {
		t.Fatalf("telemetry counters: %#v", agent.Telemetry)
	}
	if agent.Telemetry.ResolverLastError != "temporary error" {
		t.Fatalf("resolver error: got %q", agent.Telemetry.ResolverLastError)
	}
	if agent.Telemetry.BPFMainEventsSubmitted != 11 || agent.Telemetry.BPFGRPCRingbufReserveFailed != 2 {
		t.Fatalf("bpf telemetry counters: %#v", agent.Telemetry)
	}
	if agent.Telemetry.BPFStatsLastError != "stats read failed" {
		t.Fatalf("bpf stats error: got %q", agent.Telemetry.BPFStatsLastError)
	}
	if agent.Telemetry.GRPCUprobeAttached != 3 || agent.Telemetry.GRPCUprobeFailed != 1 || agent.Telemetry.GRPCUprobeRetryPending != 1 {
		t.Fatalf("grpc attach telemetry: %#v", agent.Telemetry)
	}
}

// TestGetEvents_GRPCFields는 /api/v1/events 응답에 gRPC 필드가 포함되는지 검증한다.
func TestGetEvents_GRPCFields(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:     2,
			Namespace:    "default",
			PodName:      "greeter-abc12-xyz01",
			GrpcStreamId: 1,
			GrpcPath:     "/helloworld.Greeter/SayHello",
			GrpcStatus:   0,
			LatencyNs:    5_000_000,
		},
	}}

	r := newRouter(s)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/events?limit=10", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp eventsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if resp.Count != 1 {
		t.Fatalf("count: got %d, want 1", resp.Count)
	}
	ev := resp.Events[0]
	if ev.GrpcPath != "/helloworld.Greeter/SayHello" {
		t.Errorf("grpc_path: got %q", ev.GrpcPath)
	}
	if ev.GrpcStreamId != 1 {
		t.Errorf("grpc_stream_id: got %d, want 1", ev.GrpcStreamId)
	}
	if ev.GrpcStatus == nil || *ev.GrpcStatus != 0 {
		t.Errorf("grpc_status: got %v, want 0", ev.GrpcStatus)
	}
	if ev.LatencyMs < 4.9 || ev.LatencyMs > 5.1 {
		t.Errorf("latency_ms: got %.2f, want ~5.0", ev.LatencyMs)
	}
}

func TestGetEvents_PendingGRPCStatusOmitted(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:     2,
			Namespace:    "default",
			PodName:      "greeter-abc12-xyz01",
			GrpcStreamId: 1,
			GrpcPath:     "/helloworld.Greeter/SayHello",
			GrpcStatus:   -1,
		},
	}}

	r := newRouter(s)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/events?limit=10", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp eventsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Events) != 1 {
		t.Fatalf("events: got %d, want 1", len(resp.Events))
	}
	if resp.Events[0].GrpcStatus != nil {
		t.Fatalf("pending grpc_status should be omitted, got %v", *resp.Events[0].GrpcStatus)
	}
}

// TestGetTopology_GRPCEdge는 gRPC 이벤트가 topology 엣지에 포함되는지 검증한다.
func TestGetTopology_GRPCEdge(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   2,
			Namespace:  "default",
			PodName:    "greeter-abc12-xyz01",
			RemotePod:  "client-def34-uvw56",
			RemoteNs:   "default",
			Direction:  0, // SEND (server-side response)
			GrpcPath:   "/helloworld.Greeter/SayHello",
			GrpcStatus: 0, // OK
		},
	}}

	r := newRouter(s)
	time.Sleep(50 * time.Millisecond) // aggregator goroutine이 이벤트를 처리할 시간
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Nodes) < 2 {
		t.Errorf("nodes: got %d, want at least 2", len(resp.Nodes))
	}
	if len(resp.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1", len(resp.Edges))
	}
	edge := resp.Edges[0]
	if edge.Total != 1 {
		t.Errorf("edge.total: got %d, want 1", edge.Total)
	}
	if edge.Success != 1 {
		t.Errorf("edge.success: got %d, want 1", edge.Success)
	}
	if edge.SuccessRate != 100.0 {
		t.Errorf("edge.success_rate: got %.1f, want 100.0", edge.SuccessRate)
	}
	if edge.ObservedBy != edgeObservedByMetrics || edge.ObservedOnly {
		t.Errorf("edge observation metadata: got observed_by=%q observed_only=%v", edge.ObservedBy, edge.ObservedOnly)
	}
	if !edge.HasSemanticMetrics || edge.SemanticCount != 1 || edge.TCPHintCount != 0 {
		t.Errorf("edge semantic summary: semantic=%v semantic_count=%d tcp_hint_count=%d", edge.HasSemanticMetrics, edge.SemanticCount, edge.TCPHintCount)
	}
	if edge.MethodCount != 1 {
		t.Errorf("edge method_count: got %d, want 1", edge.MethodCount)
	}
	if !reflect.DeepEqual(edge.Protocols, []string{edgeProtocolGRPC}) {
		t.Errorf("edge protocols: got %+v, want [grpc]", edge.Protocols)
	}
	if !reflect.DeepEqual(edge.ObservationSources, []string{edgeObservedByMetrics}) {
		t.Errorf("edge observation_sources: got %+v, want [metrics]", edge.ObservationSources)
	}
	if edge.SourceType != "workload" || edge.TargetType != "workload" {
		t.Errorf("edge endpoint types: got %s -> %s", edge.SourceType, edge.TargetType)
	}
}

func TestGetTopology_EdgeJSONIncludesObservationSummary(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   2,
			Namespace:  "default",
			PodName:    "greeter-abc12-xyz01",
			RemotePod:  "client-def34-uvw56",
			RemoteNs:   "default",
			Direction:  0,
			GrpcPath:   "/helloworld.Greeter/SayHello",
			GrpcStatus: 0,
		},
	}}

	r := newRouter(s)
	time.Sleep(50 * time.Millisecond)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var raw struct {
		Edges []map[string]any `json:"edges"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(raw.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1", len(raw.Edges))
	}
	edge := raw.Edges[0]
	for _, field := range []string{
		"observation_sources",
		"protocols",
		"has_semantic_metrics",
		"semantic_count",
		"tcp_hint_count",
		"method_count",
	} {
		if _, ok := edge[field]; !ok {
			t.Fatalf("edge JSON missing %q: %+v", field, edge)
		}
	}
	if protocols, ok := edge["protocols"].([]any); !ok || len(protocols) != 1 || protocols[0] != edgeProtocolGRPC {
		t.Fatalf("edge protocols JSON = %#v", edge["protocols"])
	}
}

// TestGetTopology_GRPCErrorEdge는 gRPC 에러가 topology 엣지의 error count에 반영되는지 검증한다.
func TestGetTopology_GRPCErrorEdge(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol: 2, Namespace: "ns", PodName: "svc-aaa11-bbb22",
			RemotePod: "caller-ccc33-ddd44", RemoteNs: "ns",
			Direction: 0, GrpcPath: "/svc/M", GrpcStatus: 14, // error
		},
		{
			Protocol: 2, Namespace: "ns", PodName: "svc-aaa11-bbb22",
			RemotePod: "caller-ccc33-ddd44", RemoteNs: "ns",
			Direction: 0, GrpcPath: "/svc/M", GrpcStatus: 0, // ok
		},
	}}

	r := newRouter(s)
	time.Sleep(50 * time.Millisecond) // aggregator goroutine이 이벤트를 처리할 시간
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	json.Unmarshal(w.Body.Bytes(), &resp)

	if len(resp.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1", len(resp.Edges))
	}
	edge := resp.Edges[0]
	if edge.Total != 2 {
		t.Errorf("total: got %d, want 2", edge.Total)
	}
	if edge.Success != 1 {
		t.Errorf("success: got %d, want 1", edge.Success)
	}
	if edge.Error != 1 {
		t.Errorf("error: got %d, want 1", edge.Error)
	}
}

// TestGetTopology_PendingGRPCSkipped는 GrpcStatus == -1(응답 대기 중)인
// 이벤트가 topology에 포함되지 않는지 검증한다.
func TestGetTopology_PendingGRPCSkipped(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol: 2, Namespace: "ns", PodName: "svc-aaa11-bbb22",
			RemotePod: "caller-ccc33-ddd44", RemoteNs: "ns",
			Direction: 0, GrpcPath: "/svc/M", GrpcStatus: -1, // 미수신 sentinel
		},
	}}

	r := newRouter(s)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	json.Unmarshal(w.Body.Bytes(), &resp)

	if len(resp.Edges) != 0 {
		t.Errorf("pending gRPC should not appear in topology, got %d edges", len(resp.Edges))
	}
}

func TestGetTopology_ConnectionHintEdge(t *testing.T) {
	s := &fakeStore{}
	conns := connstore.New(time.Minute)
	conns.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "default",
		PodName:       "frontend-abcdef123-bbb22",
		RemoteNs:      "default",
		RemotePod:     "productcatalogservice-abcdef123-ddd44",
		ConnDirection: connstore.DirectionLocalToRemote,
	})

	r := newRouterWithConns(s, conns)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1", len(resp.Edges))
	}
	edge := resp.Edges[0]
	if edge.Source != "default/frontend" || edge.Target != "default/productcatalogservice" {
		t.Fatalf("edge = %s -> %s", edge.Source, edge.Target)
	}
	if edge.Total != 0 || edge.Success != 0 || edge.Error != 0 {
		t.Fatalf("connection hint edge should not have metrics: %+v", edge)
	}
	if edge.ObservedBy != edgeObservedByConnHint || !edge.ObservedOnly {
		t.Fatalf("connection hint metadata = observed_by:%q observed_only:%v", edge.ObservedBy, edge.ObservedOnly)
	}
	if edge.HasSemanticMetrics || edge.SemanticCount != 0 || edge.TCPHintCount != 1 {
		t.Fatalf("connection hint summary = semantic:%v semantic_count:%d tcp_hint_count:%d", edge.HasSemanticMetrics, edge.SemanticCount, edge.TCPHintCount)
	}
	if edge.MethodCount != 0 {
		t.Fatalf("connection hint method_count = %d, want 0", edge.MethodCount)
	}
	if !reflect.DeepEqual(edge.Protocols, []string{edgeProtocolTCP}) {
		t.Fatalf("connection hint protocols = %+v, want [tcp]", edge.Protocols)
	}
	if !reflect.DeepEqual(edge.ObservationSources, []string{edgeObservedByConnHint}) {
		t.Fatalf("connection hint observation_sources = %+v, want [conn_hint]", edge.ObservationSources)
	}
	if edge.LastSeen == 0 {
		t.Fatalf("connection hint edge should expose last_seen")
	}
	if edge.SourceType != "workload" || edge.TargetType != "workload" {
		t.Fatalf("connection hint endpoint types = %s -> %s", edge.SourceType, edge.TargetType)
	}
}

func TestGetTopology_MetricAndConnectionHintEdge(t *testing.T) {
	server := "productcatalogservice-abcdef123-ddd44"
	client := "frontend-abcdef123-bbb22"
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "default",
			PodName:    server,
			RemoteNs:   "default",
			RemotePod:  client,
			Direction:  0,
			HttpMethod: "GET",
			HttpPath:   "/products",
			HttpStatus: 200,
		},
	}}
	conns := connstore.New(time.Minute)
	conns.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "default",
		PodName:       client,
		RemoteNs:      "default",
		RemotePod:     server,
		ConnDirection: connstore.DirectionLocalToRemote,
	})

	r := newRouterWithConns(s, conns)
	time.Sleep(50 * time.Millisecond)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1: %+v", len(resp.Edges), resp.Edges)
	}
	edge := resp.Edges[0]
	if edge.Source != "default/frontend" || edge.Target != "default/productcatalogservice" {
		t.Fatalf("edge = %s -> %s", edge.Source, edge.Target)
	}
	if edge.Total != 1 || edge.Success != 1 {
		t.Fatalf("metric counts not preserved on merged edge: %+v", edge)
	}
	if edge.ObservedBy != edgeObservedByBoth || edge.ObservedOnly {
		t.Fatalf("merged edge metadata = observed_by:%q observed_only:%v", edge.ObservedBy, edge.ObservedOnly)
	}
	if !edge.HasSemanticMetrics || edge.SemanticCount != 1 || edge.TCPHintCount != 1 {
		t.Fatalf("merged edge summary = semantic:%v semantic_count:%d tcp_hint_count:%d", edge.HasSemanticMetrics, edge.SemanticCount, edge.TCPHintCount)
	}
	if edge.MethodCount != 1 {
		t.Fatalf("merged edge method_count = %d, want 1", edge.MethodCount)
	}
	if !reflect.DeepEqual(edge.Protocols, []string{edgeProtocolHTTP, edgeProtocolTCP}) {
		t.Fatalf("merged edge protocols = %+v, want [http tcp]", edge.Protocols)
	}
	if !reflect.DeepEqual(edge.ObservationSources, []string{edgeObservedByMetrics, edgeObservedByConnHint}) {
		t.Fatalf("merged edge observation_sources = %+v, want [metrics conn_hint]", edge.ObservationSources)
	}
	if edge.LastSeen == 0 {
		t.Fatalf("merged edge should carry connection hint last_seen")
	}
}

func TestGetTopology_NodeEndpointType(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "cloudflare",
			PodName:    "cloudflare-tunnel-cloudflare-tunnel-remote-6d5d6b9df8-fm76v",
			RemoteNs:   model.NodeEndpointNamespace,
			RemotePod:  "main-cluster01-default-worker-node-1",
			Direction:  0,
			HttpMethod: "GET",
			HttpPath:   "/ready",
			HttpStatus: 200,
		},
	}}

	r := newRouter(s)
	time.Sleep(50 * time.Millisecond)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	for _, n := range resp.Nodes {
		if n.ID == "node/main-cluster01-default-worker-node-1" {
			if n.Type != "node" || n.Namespace != "node" || n.Workload != "main-cluster01-default-worker-node-1" {
				t.Fatalf("node endpoint = %+v", n)
			}
			if n.Name != "main-cluster01-default-worker-node-1" || n.DisplayName != "main-cluster01-default-worker-node-1" {
				t.Fatalf("node endpoint display fields = %+v", n)
			}
			return
		}
	}
	t.Fatalf("node endpoint not found in %+v", resp.Nodes)
}

func TestGetTopology_NodeEndpointEdgeType(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "cloudflare",
			PodName:    "cloudflare-tunnel-cloudflare-tunnel-remote-6d5d6b9df8-fm76v",
			RemoteNs:   model.NodeEndpointNamespace,
			RemotePod:  "main-cluster01-default-worker-node-1",
			Direction:  0,
			HttpMethod: "GET",
			HttpPath:   "/ready",
			HttpStatus: 200,
		},
	}}

	r := newRouter(s)
	time.Sleep(50 * time.Millisecond)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1", len(resp.Edges))
	}
	edge := resp.Edges[0]
	if edge.Source != "node/main-cluster01-default-worker-node-1" {
		t.Fatalf("source = %q, want node endpoint", edge.Source)
	}
	if edge.SourceType != "node" || edge.TargetType != "workload" {
		t.Fatalf("edge endpoint types = %s -> %s", edge.SourceType, edge.TargetType)
	}
}

func TestGetTopology_ServiceEndpointEdgeType(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "default",
			PodName:    "frontend-abcdef123-bbb22",
			RemoteNs:   "default",
			RemotePod:  "kubernetes",
			RemoteKind: model.EndpointKindService,
			Direction:  1,
			HttpMethod: "GET",
			HttpPath:   "/api",
			HttpStatus: 200,
		},
	}}

	r := newRouter(s)
	time.Sleep(50 * time.Millisecond)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Edges) != 1 {
		t.Fatalf("edges: got %d, want 1", len(resp.Edges))
	}
	edge := resp.Edges[0]
	if edge.Source != "default/frontend" || edge.Target != "service/default/kubernetes" {
		t.Fatalf("edge = %s -> %s", edge.Source, edge.Target)
	}
	if edge.SourceType != "workload" || edge.TargetType != "service" {
		t.Fatalf("edge endpoint types = %s -> %s", edge.SourceType, edge.TargetType)
	}

	for _, n := range resp.Nodes {
		if n.ID == "service/default/kubernetes" {
			if n.Type != "service" || n.Namespace != "default" || n.Workload != "kubernetes" {
				t.Fatalf("service endpoint = %+v", n)
			}
			return
		}
	}
	t.Fatalf("service endpoint not found in %+v", resp.Nodes)
}

func TestGetTopology_ServiceBackendEdge(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "nefi-demo",
			PodName:    "grpc-trafficgen-75d74bccd4-fq85g",
			RemoteNs:   "nefi-demo",
			RemotePod:  "grpcbin",
			RemoteKind: model.EndpointKindService,
			Direction:  1,
			HttpMethod: "GET",
			HttpPath:   "/api",
			HttpStatus: 200,
		},
	}}
	pods := &fakePodLister{backends: []serverk8s.ServiceBackend{
		{
			ServiceNamespace: "nefi-demo",
			ServiceName:      "grpcbin",
			BackendNamespace: "nefi-demo",
			BackendPod:       "grpcbin-66ddd45bbd-sz2bm",
		},
		{
			ServiceNamespace: "nefi-demo",
			ServiceName:      "grpcbin",
			BackendNamespace: "nefi-demo",
			BackendPod:       "grpcbin-66ddd45bbd-abcd1",
		},
	}}

	r := newRouterWithMetadata(s, pods)
	time.Sleep(50 * time.Millisecond)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Edges) != 2 {
		t.Fatalf("edges: got %d, want 2: %+v", len(resp.Edges), resp.Edges)
	}
	var edge *topoEdge
	for i := range resp.Edges {
		if resp.Edges[i].Kind == edgeKindServiceBackend {
			edge = &resp.Edges[i]
			break
		}
	}
	if edge == nil {
		t.Fatalf("service backend edge not found: %+v", resp.Edges)
	}
	if edge.Source != "service/nefi-demo/grpcbin" || edge.Target != "nefi-demo/grpcbin" {
		t.Fatalf("backend edge = %s -> %s", edge.Source, edge.Target)
	}
	if edge.Kind != edgeKindServiceBackend || edge.ObservedBy != edgeObservedByBackend || !edge.ObservedOnly {
		t.Fatalf("backend edge metadata = kind:%q observed_by:%q observed_only:%v", edge.Kind, edge.ObservedBy, edge.ObservedOnly)
	}
	if edge.HasSemanticMetrics || edge.SemanticCount != 0 || edge.TCPHintCount != 0 {
		t.Fatalf("backend edge summary = semantic:%v semantic_count:%d tcp_hint_count:%d", edge.HasSemanticMetrics, edge.SemanticCount, edge.TCPHintCount)
	}
	if edge.MethodCount != 0 {
		t.Fatalf("backend edge method_count = %d, want 0", edge.MethodCount)
	}
	if !reflect.DeepEqual(edge.ObservationSources, []string{edgeObservedByBackend}) {
		t.Fatalf("backend edge observation_sources = %+v, want [service_backend]", edge.ObservationSources)
	}
	if edge.SourceType != "service" || edge.TargetType != "workload" {
		t.Fatalf("backend edge types = %s -> %s", edge.SourceType, edge.TargetType)
	}
}

func TestGetTopology_ServiceBackendEdgeRequiresObservedService(t *testing.T) {
	s := &fakeStore{}
	pods := &fakePodLister{backends: []serverk8s.ServiceBackend{
		{
			ServiceNamespace: "nefi-demo",
			ServiceName:      "grpcbin",
			BackendNamespace: "nefi-demo",
			BackendPod:       "grpcbin-66ddd45bbd-sz2bm",
		},
	}}

	r := newRouterWithMetadata(s, pods)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology", nil)
	r.ServeHTTP(w, req)

	var resp topoResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Edges) != 0 || len(resp.Nodes) != 0 {
		t.Fatalf("metadata-only service should not appear: nodes=%+v edges=%+v", resp.Nodes, resp.Edges)
	}
}

func TestSortTopologyResponse(t *testing.T) {
	nodes := []topoNode{
		{ID: "z/ns", Type: "workload"},
		{ID: "a/ns", Type: "service"},
		{ID: "a/ns", Type: "node"},
	}
	sortTopoNodes(nodes)
	gotNodes := []string{
		nodes[0].ID + "/" + nodes[0].Type,
		nodes[1].ID + "/" + nodes[1].Type,
		nodes[2].ID + "/" + nodes[2].Type,
	}
	wantNodes := []string{"a/ns/node", "a/ns/service", "z/ns/workload"}
	if !reflect.DeepEqual(gotNodes, wantNodes) {
		t.Fatalf("sorted nodes = %+v, want %+v", gotNodes, wantNodes)
	}

	edges := []topoEdge{
		{ID: "z->b", Source: "z", Target: "b", Kind: edgeKindTrafficMetric},
		{ID: "a->c", Source: "a", Target: "c", Kind: edgeKindTrafficMetric},
		{ID: "a->b/backend", Source: "a", Target: "b", Kind: edgeKindServiceBackend},
		{ID: "a->b/metric", Source: "a", Target: "b", Kind: edgeKindTrafficMetric},
	}
	sortTopoEdges(edges)
	gotEdges := []string{edges[0].ID, edges[1].ID, edges[2].ID, edges[3].ID}
	wantEdges := []string{"a->b/backend", "a->b/metric", "a->c", "z->b"}
	if !reflect.DeepEqual(gotEdges, wantEdges) {
		t.Fatalf("sorted edges = %+v, want %+v", gotEdges, wantEdges)
	}
}

func TestGetEdgeLatencyIncludesMethodSummaries(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "ns",
			PodName:    "server-abcdef123-abcde",
			RemoteNs:   "ns",
			RemotePod:  "client-abcdef123-abcde",
			Direction:  0,
			HttpMethod: "GET",
			HttpPath:   "/ready",
			HttpStatus: 200,
			LatencyNs:  10_000_000,
		},
		{
			Protocol:   1,
			Namespace:  "ns",
			PodName:    "server-abcdef123-abcde",
			RemoteNs:   "ns",
			RemotePod:  "client-abcdef123-abcde",
			Direction:  0,
			HttpMethod: "GET",
			HttpPath:   "/ready",
			HttpStatus: 500,
			LatencyNs:  30_000_000,
		},
		{
			Protocol:   2,
			Namespace:  "ns",
			PodName:    "server-abcdef123-abcde",
			RemoteNs:   "ns",
			RemotePod:  "client-abcdef123-abcde",
			Direction:  0,
			GrpcPath:   "/pkg.Service/Call",
			GrpcStatus: 0,
			LatencyNs:  5_000_000,
		},
		{
			Protocol:   2,
			Namespace:  "ns",
			PodName:    "server-abcdef123-abcde",
			RemoteNs:   "ns",
			RemotePod:  "client-abcdef123-abcde",
			Direction:  0,
			GrpcPath:   "/pkg.Service/Pending",
			GrpcStatus: -1,
		},
	}}

	r := newRouter(s)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/topology/edge/latency?src=ns/client&dst=ns/server", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp edgeLatencyResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if resp.MatchedEvents != 4 {
		t.Fatalf("matched_events = %d, want 4", resp.MatchedEvents)
	}
	if resp.SampleCount != 3 {
		t.Fatalf("sample_count = %d, want 3", resp.SampleCount)
	}
	if len(resp.Methods) != 2 {
		t.Fatalf("methods = %+v, want 2 completed semantic summaries", resp.Methods)
	}

	httpSummary := resp.Methods[0]
	if httpSummary.Protocol != "http" || httpSummary.Method != "GET" || httpSummary.Path != "/ready" {
		t.Fatalf("http summary identity = %+v", httpSummary)
	}
	if httpSummary.Total != 2 || httpSummary.Success != 1 || httpSummary.Error != 1 {
		t.Fatalf("http counts = %+v", httpSummary)
	}
	if httpSummary.AvgLatencyMs != 20 {
		t.Fatalf("http avg latency = %.1f, want 20", httpSummary.AvgLatencyMs)
	}
	if len(httpSummary.StatusCounts) != 2 || httpSummary.StatusCounts[0].Status != 200 || httpSummary.StatusCounts[1].Status != 500 {
		t.Fatalf("http status counts = %+v", httpSummary.StatusCounts)
	}

	grpcSummary := resp.Methods[1]
	if grpcSummary.Protocol != "grpc" || grpcSummary.Method != "gRPC" || grpcSummary.Path != "/pkg.Service/Call" {
		t.Fatalf("grpc summary identity = %+v", grpcSummary)
	}
	if grpcSummary.Total != 1 || grpcSummary.Success != 1 || grpcSummary.Error != 0 {
		t.Fatalf("grpc counts = %+v", grpcSummary)
	}
	if len(grpcSummary.StatusCounts) != 1 || grpcSummary.StatusCounts[0].Status != 0 {
		t.Fatalf("grpc status counts = %+v", grpcSummary.StatusCounts)
	}
}

func TestEndpointTypeFromID(t *testing.T) {
	tests := map[string]string{
		"default/frontend":                  "workload",
		"default/kubernetes":                "service",
		"service/default/kubernetes":        "service",
		"node/main-cluster01-worker-node-1": "node",
		"127.0.0.1":                         "loopback",
		"127.10.20.30":                      "loopback",
		"::1":                               "loopback",
		"10.0.0.15":                         "external_ip",
		"unknown-endpoint":                  "external",
	}

	for id, want := range tests {
		if got := endpointTypeFromID(id, ""); got != want {
			t.Fatalf("endpointTypeFromID(%q) = %q, want %q", id, got, want)
		}
	}
}

func TestGetNamespacesIncludesObservedAndMetadataSources(t *testing.T) {
	s := &fakeStore{events: []*nefiv1.TraceEvent{
		{
			Protocol:   1,
			Namespace:  "http-ns",
			PodName:    "api-abcdef123-abcde",
			HttpMethod: "GET",
			HttpPath:   "/ready",
			HttpStatus: 200,
		},
	}}
	conns := connstore.New(time.Minute)
	conns.AddHint(&nefiv1.TraceEvent{
		IsConnHint:    true,
		Namespace:     "tcp-ns",
		PodName:       "redis-monitor-abcdef123-abcde",
		RemoteNs:      "tcp-ns",
		RemotePod:     "redis-abcdef123-abcde",
		ConnDirection: connstore.DirectionLocalToRemote,
	})
	pods := &fakePodLister{
		namespaces: []string{"pod-ns", "kube-system"},
		backends: []serverk8s.ServiceBackend{
			{
				ServiceNamespace: "svc-ns",
				ServiceName:      "api",
				BackendNamespace: "svc-ns",
				BackendPod:       "api-abcdef123-abcde",
			},
			{
				ServiceNamespace: "kube-system",
				ServiceName:      "kube-dns",
				BackendNamespace: "kube-system",
				BackendPod:       "coredns-abcdef123-abcde",
			},
		},
	}

	r := newRouterWithConnsAndMetadata(s, conns, pods)
	time.Sleep(50 * time.Millisecond)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/v1/namespaces", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("status: got %d, want 200", w.Code)
	}

	var resp namespacesResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	wantNamespaces := []string{"http-ns", "pod-ns", "svc-ns", "tcp-ns"}
	if len(resp.Namespaces) != len(wantNamespaces) {
		t.Fatalf("namespaces = %v, want %v", resp.Namespaces, wantNamespaces)
	}
	for i, want := range wantNamespaces {
		if resp.Namespaces[i] != want {
			t.Fatalf("namespaces = %v, want %v", resp.Namespaces, wantNamespaces)
		}
	}

	sources := make(map[string][]string)
	for _, item := range resp.Items {
		sources[item.Namespace] = item.Sources
	}
	assertSources := func(namespace string, want []string) {
		t.Helper()
		got := sources[namespace]
		if len(got) != len(want) {
			t.Fatalf("%s sources = %v, want %v", namespace, got, want)
		}
		for i := range want {
			if got[i] != want[i] {
				t.Fatalf("%s sources = %v, want %v", namespace, got, want)
			}
		}
	}
	assertSources("http-ns", []string{namespaceSourceMetrics})
	assertSources("tcp-ns", []string{namespaceSourceTCPHint})
	assertSources("pod-ns", []string{namespaceSourceK8s})
	assertSources("svc-ns", []string{namespaceSourceServiceBackend})
	if _, ok := sources["kube-system"]; ok {
		t.Fatalf("default excluded namespace should not be listed from metadata")
	}
}
