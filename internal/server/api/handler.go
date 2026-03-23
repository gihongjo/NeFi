// Package api는 gin 기반 REST API 핸들러를 제공한다.
//
// 엔드포인트:
//
//	GET /healthz                         — 헬스체크
//	GET /api/v1/stats?window=60          — aggregator 슬라이딩 윈도우 집계 결과
//	GET /api/v1/events?limit=100         — store 최근 이벤트 목록
//	GET /api/v1/topology?limit=5000      — workload 간 트래픽 토폴로지
//	GET /api/v1/namespaces               — 알려진 namespace 목록
package api

import (
	"net/http"
	"sort"

	"github.com/gin-gonic/gin"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/server/aggregator"
	"github.com/gihongjo/nefi/internal/server/store"
)

// ---- Request / Response 타입 ----

type statsQuery struct {
	Window int `form:"window" binding:"omitempty,min=1,max=300"`
}

type eventsQuery struct {
	Limit     int    `form:"limit" binding:"omitempty,min=1,max=10000"`
	Namespace string `form:"namespace"`
}

type statsResponse struct {
	WindowSec int                       `json:"window_sec"`
	Endpoints []aggregator.EndpointStat `json:"endpoints"`
}

type eventsResponse struct {
	Count  int             `json:"count"`
	Events []eventResponse `json:"events"`
}

type eventResponse struct {
	TimestampNs     uint64  `json:"ts"`
	PID             uint32  `json:"pid"`
	FD              uint32  `json:"fd"`
	MsgSize         uint32  `json:"msg_size"`
	Direction       uint32  `json:"direction"`
	Protocol        uint32  `json:"protocol"`
	Comm            string  `json:"comm"`
	Namespace       string  `json:"namespace,omitempty"`
	PodName         string  `json:"pod_name,omitempty"`
	NodeName        string  `json:"node_name,omitempty"`
	HttpMethod      string  `json:"http_method,omitempty"`
	HttpPath        string  `json:"http_path,omitempty"`
	HttpStatus      int32   `json:"http_status,omitempty"`
	HttpContentType string  `json:"http_content_type,omitempty"`
	LatencyMs       float64 `json:"latency_ms,omitempty"`
	GrpcPath        string  `json:"grpc_path,omitempty"`
	GrpcStatus      int32   `json:"grpc_status,omitempty"`
	GrpcStreamId    uint32  `json:"grpc_stream_id,omitempty"`
}

// ---- Handler ----

// PodLister는 K8s pod 정보를 조회하는 선택적 인터페이스다.
// nil이어도 무방하며, 없으면 store 이벤트에서 namespace를 추출한다.
type PodLister interface {
	ListNamespaces() []string
}

// Handler는 REST API 핸들러 의존성을 보유한다.
type Handler struct {
	store store.Store
	agg   *aggregator.Aggregator
	pods  PodLister // nil if no K8s pod source
}

// New는 Handler를 생성한다. pods는 nil이어도 된다.
func New(s store.Store, agg *aggregator.Aggregator, pods PodLister) *Handler {
	return &Handler{store: s, agg: agg, pods: pods}
}

// Register는 라우터에 엔드포인트를 등록한다.
// gin.Engine 대신 gin.IRouter를 받아 RouterGroup에도 마운트 가능하다.
func (h *Handler) Register(r gin.IRouter) {
	r.GET("/healthz", h.healthz)

	v1 := r.Group("/api/v1")
	{
		v1.GET("/stats", h.getStats)
		v1.GET("/events", h.getEvents)
		v1.GET("/topology", h.getTopology)
		v1.GET("/namespaces", h.getNamespaces)
	}
}

// GET /healthz
func (h *Handler) healthz(c *gin.Context) {
	c.String(http.StatusOK, "ok")
}

// GET /api/v1/stats?window=60
// window: 1~300 (초), 기본값 60
func (h *Handler) getStats(c *gin.Context) {
	var q statsQuery
	if err := c.ShouldBindQuery(&q); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if q.Window == 0 {
		q.Window = aggregator.DefaultWindowSec
	}

	c.JSON(http.StatusOK, statsResponse{
		WindowSec: q.Window,
		Endpoints: h.agg.Snapshot(q.Window),
	})
}

// GET /api/v1/events?limit=100&namespace=default
// limit: 1~10000, 기본값 100
// namespace: 특정 namespace만 반환 (빈 문자열이면 전체)
func (h *Handler) getEvents(c *gin.Context) {
	var q eventsQuery
	if err := c.ShouldBindQuery(&q); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if q.Limit == 0 {
		q.Limit = 100
	}

	events := h.store.RecentFiltered(q.Limit, q.Namespace)
	c.JSON(http.StatusOK, eventsResponse{
		Count:  len(events),
		Events: toEventList(events),
	})
}

func toEventList(events []*nefiv1.TraceEvent) []eventResponse {
	result := make([]eventResponse, 0, len(events))
	for _, ev := range events {
		latencyMs := 0.0
		if ev.LatencyNs > 0 {
			latencyMs = float64(ev.LatencyNs) / 1e6
		}
		result = append(result, eventResponse{
			TimestampNs:     ev.TimestampNs,
			PID:             ev.Pid,
			FD:              ev.Fd,
			MsgSize:         ev.MsgSize,
			Direction:       ev.Direction,
			Protocol:        ev.Protocol,
			Comm:            ev.Comm,
			Namespace:       ev.Namespace,
			PodName:         ev.PodName,
			NodeName:        ev.NodeName,
			HttpMethod:      ev.HttpMethod,
			HttpPath:        ev.HttpPath,
			HttpStatus:      ev.HttpStatus,
			HttpContentType: ev.HttpContentType,
			LatencyMs:       latencyMs,
			GrpcPath:        ev.GrpcPath,
			GrpcStatus:      ev.GrpcStatus,
			GrpcStreamId:    ev.GrpcStreamId,
		})
	}
	return result
}

// ---- Topology ----

type topoQuery struct {
	Limit     int    `form:"limit" binding:"omitempty,min=1,max=50000"`
	Namespace string `form:"namespace"`
	Window    int    `form:"window" binding:"omitempty,min=1,max=300"`
}

type topoNode struct {
	ID        string `json:"id"`
	Namespace string `json:"namespace"`
	Workload  string `json:"workload"`
}

type topoEdge struct {
	ID           string  `json:"id"`
	Source       string  `json:"source"`
	Target       string  `json:"target"`
	Total        int64   `json:"total"`
	Success      int64   `json:"success"`
	Error        int64   `json:"error"`
	SuccessRate  float64 `json:"success_rate"`
	AvgLatencyMs float64 `json:"avg_latency_ms"` // 평균 레이턴시 (ms), 0이면 미측정
}

type topoResponse struct {
	Nodes []topoNode `json:"nodes"`
	Edges []topoEdge `json:"edges"`
}

// GET /api/v1/topology?limit=5000&namespace=default&window=300
// 노드: store 최근 이벤트에서 pod 노드 수집 (즉시 표시)
// 엣지: aggregator 5분 슬라이딩 윈도우에서 수집 (안정적, 링 버퍼 turnover 무관)
func (h *Handler) getTopology(c *gin.Context) {
	var q topoQuery
	if err := c.ShouldBindQuery(&q); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if q.Limit == 0 {
		q.Limit = 5000
	}
	if q.Window == 0 {
		q.Window = 300
	}

	// 노드 수집: store 최근 이벤트에서 PodName이 있는 로컬 노드
	events := h.store.RecentFiltered(q.Limit, q.Namespace)
	nodeSet := make(map[string]topoNode)
	for _, ev := range events {
		if ev.PodName == "" {
			continue
		}
		localWorkload := aggregator.WorkloadName(ev.PodName)
		localID := localWorkload
		if ev.Namespace != "" {
			localID = ev.Namespace + "/" + localWorkload
		}
		if _, ok := nodeSet[localID]; !ok {
			nodeSet[localID] = topoNode{
				ID:        localID,
				Namespace: ev.Namespace,
				Workload:  localWorkload,
			}
		}
	}

	// 엣지 수집: aggregator 슬라이딩 윈도우 (5분 기본) — 링 버퍼 turnover와 무관하게 안정적
	edgesRaw := h.agg.SnapshotEdges(q.Window)
	edges := make([]topoEdge, 0, len(edgesRaw))
	for ek, ec := range edgesRaw {
		// namespace 필터 적용
		if q.Namespace != "" {
			srcNs, dstNs := namespaceFromID(ek.Src), namespaceFromID(ek.Dst)
			if srcNs != q.Namespace && dstNs != q.Namespace {
				continue
			}
		}

		// 엣지 양 끝 노드가 nodeSet에 없으면 추가 (리모트 노드 포함)
		for _, id := range []string{ek.Src, ek.Dst} {
			if _, ok := nodeSet[id]; !ok {
				ns, workload := splitNodeID(id)
				nodeSet[id] = topoNode{ID: id, Namespace: ns, Workload: workload}
			}
		}

		rate := 0.0
		if ec.Total > 0 {
			rate = float64(ec.Success) / float64(ec.Total) * 100
		}
		avgLatencyMs := 0.0
		if ec.LatencyCount > 0 {
			avgLatencyMs = float64(ec.LatencySum) / float64(ec.LatencyCount) / 1e6
		}
		edges = append(edges, topoEdge{
			ID:           ek.Src + "->" + ek.Dst,
			Source:       ek.Src,
			Target:       ek.Dst,
			Total:        ec.Total,
			Success:      ec.Success,
			Error:        ec.Error,
			SuccessRate:  rate,
			AvgLatencyMs: avgLatencyMs,
		})
	}

	nodes := make([]topoNode, 0, len(nodeSet))
	for _, n := range nodeSet {
		nodes = append(nodes, n)
	}

	c.JSON(http.StatusOK, topoResponse{Nodes: nodes, Edges: edges})
}

// namespaceFromID는 "ns/workload" 형태에서 ns를 반환한다. "/" 없으면 "".
func namespaceFromID(id string) string {
	for i, c := range id {
		if c == '/' {
			return id[:i]
		}
	}
	return ""
}

// splitNodeID는 "ns/workload" → (ns, workload), "workload" → ("", workload).
func splitNodeID(id string) (ns, workload string) {
	for i, c := range id {
		if c == '/' {
			return id[:i], id[i+1:]
		}
	}
	return "", id
}

// GET /api/v1/namespaces
// 최근 5분 이내 트래픽이 관측된 namespace 목록을 반환한다.
func (h *Handler) getNamespaces(c *gin.Context) {
	stats := h.agg.Snapshot(300)
	nsSet := make(map[string]struct{})
	for _, s := range stats {
		if s.Namespace != "" {
			nsSet[s.Namespace] = struct{}{}
		}
	}
	namespaces := make([]string, 0, len(nsSet))
	for ns := range nsSet {
		namespaces = append(namespaces, ns)
	}
	sort.Strings(namespaces)
	c.JSON(http.StatusOK, gin.H{"namespaces": namespaces})
}
