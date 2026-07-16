// Package collector는 nefi-agent로부터 이벤트를 수신하는 gRPC 서비스를 구현한다.
//
// 역할:
//
//	NefiCollector.SendEvents: agent가 클라이언트 스트리밍으로 TraceEvent를 push하면
//	agent-side metadata를 우선 신뢰하고, metadata가 없는 compatibility 이벤트만
//	HTTP/gRPC payload fallback parser로 보강한 뒤 Store에 저장한다.
//
// HTTP 연결 추적:
//
//	요청 이벤트(method/path 있음, status 없음) → connTracker에 {pod, pid, fd} → {method, path} 저장
//	응답 이벤트(status 있음, method 없음)      → connTracker에서 꺼내 method/path 채움
//	이를 통해 응답 이벤트에도 엔드포인트 정보가 기록된다.
package collector

import (
	"bytes"
	"io"
	"log"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/semantic/grpcparse"
	"github.com/gihongjo/nefi/internal/semantic/http2parse"
	"github.com/gihongjo/nefi/internal/semantic/httpparse"
	"github.com/gihongjo/nefi/internal/server/agentstate"
	"github.com/gihongjo/nefi/internal/server/aggregator"
	"github.com/gihongjo/nefi/internal/server/connstore"
	"github.com/gihongjo/nefi/internal/server/store"
	"google.golang.org/grpc/peer"
)

// Service는 NefiCollectorServer 인터페이스를 구현한다.
type Service struct {
	nefiv1.UnimplementedNefiCollectorServer
	store     store.Store
	connStore *connstore.Store
	agents    *agentstate.Registry
	tracker   *connTracker
}

// New는 주어진 Store를 사용하는 CollectorService를 반환한다.
func New(s store.Store, cs *connstore.Store, registries ...*agentstate.Registry) *Service {
	var agents *agentstate.Registry
	if len(registries) > 0 {
		agents = registries[0]
	}
	return &Service{
		store:     s,
		connStore: cs,
		agents:    agents,
		tracker:   newConnTracker(),
	}
}

// SendEvents는 agent의 이벤트 스트림을 수신한다.
func (s *Service) SendEvents(stream nefiv1.NefiCollector_SendEventsServer) error {
	addr := ""
	if p, ok := peer.FromContext(stream.Context()); ok {
		addr = p.Addr.String()
	}
	agentID := ""
	if s.agents != nil {
		agentID = s.agents.Connect(addr)
		defer s.agents.Disconnect(agentID)
	}
	log.Printf("[collector] agent connected: %s", addr)

	var received uint64
	for {
		event, err := stream.Recv()
		if err == io.EOF {
			break
		}
		if err != nil {
			log.Printf("[collector] stream error from %s: %v", addr, err)
			return err
		}
		if event.AgentTelemetry != nil {
			if s.agents != nil {
				s.agents.RecordTelemetry(agentID, event.NodeName, event.AgentTelemetry)
			}
			received++
			continue
		}
		event.RemoteAddr = model.CanonicalRemoteAddress(event.RemoteAddr, event.RemoteIp)
		if s.agents != nil {
			s.agents.RecordEvent(agentID, event)
		}
		if event.IsConnHint && s.connStore != nil {
			s.connStore.AddHint(event)
			received++
			continue
		}
		s.processTraceEvent(event)
		received++
	}

	log.Printf("[collector] agent %s disconnected — received %d events", addr, received)
	return stream.SendAndClose(&nefiv1.CollectSummary{Received: received})
}

func (s *Service) processTraceEvent(event *nefiv1.TraceEvent) {
	s.enrichHTTP(event)
	s.enrichGRPC(event)
	s.enrichGRPCHeader(event)
	s.enrichGRPCPeer(event)
	event.HttpPath = model.FilterHTTPPath(event.HttpPath)
	event.GrpcPath = model.FilterGRPCPath(event.GrpcPath)
	event.SemanticOperation = model.FilterSemanticFieldValue(event.SemanticOperation)
	event.SemanticResource = model.FilterSemanticFieldValue(event.SemanticResource)
	event.SemanticStatus = model.FilterSemanticFieldValue(event.SemanticStatus)
	event.SemanticAttributes = model.FilterSemanticProtocolAttributes(event.SemanticProtocol, event.SemanticAttributes)
	event.Payload = nil
	s.store.Add(event)
}

// enrichGRPCHeader는 Protocol=14 (Go gRPC uprobe) 이벤트를 처리한다.
//
// BPF가 msg에 "name\0value\0" 형식으로 헤더 하나를 담아 보낸다.
//   - name=":path"       → grpcHdrCache에 저장, GrpcStatus=-1(요청)
//   - name="grpc-status" → 캐시에서 path를 꺼내 GrpcPath/GrpcStatus/LatencyNs 설정
//
// fd 필드에는 stream_id가 담겨 있다 (BPF에서 fd를 stream_id로 재사용).
// agent-side metadata가 이미 있으면 payload fallback parser를 건너뛴다.
func (s *Service) enrichGRPCHeader(event *nefiv1.TraceEvent) {
	if event.Protocol != 14 { // ProtoGRPCHeader
		return
	}
	if hasGRPCMetadata(event) {
		return
	}
	if len(event.Payload) == 0 {
		return
	}

	name, value := grpcparse.ParseHeader(event.Payload)
	if name == "" {
		return
	}

	streamID := event.Fd
	key := grpcHdrKey{PodName: event.PodName, PID: event.Pid, StreamID: streamID}

	switch name {
	case ":path":
		path := grpcparse.SanitizePath(value)
		if path == "" {
			return
		}
		s.tracker.setGRPCHdr(key, path, event.TimestampNs)
		event.GrpcStreamId = streamID
		event.GrpcPath = path
		event.GrpcStatus = -1

	case "grpc-status":
		status := grpcparse.ParseStatus(value)
		if status == grpcparse.StatusUnknown {
			return
		}
		event.GrpcStreamId = streamID
		event.GrpcStatus = status
		if path, reqTs, ok := s.tracker.popGRPCHdr(key); ok {
			event.GrpcPath = path
			if reqTs > 0 && event.TimestampNs >= reqTs {
				event.LatencyNs = event.TimestampNs - reqTs
			}
		}
	}
}

// enrichGRPC는 Protocol=2 (HTTP/2) 이벤트에서 gRPC 메타데이터를 파싱한다.
// agent-side metadata가 이미 있으면 payload fallback parser를 건너뛴다.
func (s *Service) enrichGRPC(event *nefiv1.TraceEvent) {
	if event.Protocol != 2 {
		return
	}
	if hasGRPCMetadata(event) {
		return
	}
	if len(event.Payload) == 0 {
		return
	}

	conn := connKey{PodName: event.PodName, PID: event.Pid, FD: event.Fd}
	decoder := s.tracker.hpackDecoder(conn)
	if bytes.HasPrefix(event.Payload, []byte("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")) {
		decoder = s.tracker.resetHpackDecoder(conn)
	}

	results, _ := http2parse.Parse(event.Payload, decoder)
	if len(results) == 0 {
		return
	}

	for _, result := range results {
		key := grpcHdrKey{PodName: event.PodName, PID: event.Pid, StreamID: result.StreamID}
		event.GrpcStreamId = result.StreamID

		if result.GRPCStatus >= 0 {
			event.GrpcStatus = result.GRPCStatus
			if cachedPath, reqTs, ok := s.tracker.popGRPCHdr(key); ok {
				event.GrpcPath = cachedPath
				if reqTs > 0 && event.TimestampNs >= reqTs {
					event.LatencyNs = event.TimestampNs - reqTs
				}
			}
			continue
		}

		if result.Path != "" {
			s.tracker.setGRPCHdr(key, result.Path, event.TimestampNs)
			event.GrpcPath = result.Path
			event.GrpcStatus = -1
		}
	}
}

// enrichGRPCPeer는 client-side gRPC 요청에서 확인한 remote server 정보를 이용해
// server-side gRPC 응답의 missing remote peer를 보강한다.
//
// 매핑은 server workload + stream id 기준으로만 쓰며, 같은 키에 여러 client가
// 관측되면 ambiguity로 보고 remote를 채우지 않는다.
func (s *Service) enrichGRPCPeer(event *nefiv1.TraceEvent) {
	if event.GrpcPath == "" || event.GrpcStreamId == 0 {
		return
	}

	if event.GrpcStatus == -1 && event.RemotePod != "" {
		s.rememberGRPCPeer(event)
		return
	}

	if !model.IsValidGRPCStatus(event.GrpcStatus) || event.RemotePod != "" || event.Direction != 0 {
		return
	}

	serverWorkload := aggregator.WorkloadName(event.PodName)
	key := grpcPeerKey{
		ServerNs:       event.Namespace,
		ServerWorkload: serverWorkload,
		StreamID:       event.GrpcStreamId,
	}
	if clientNs, clientWorkload, ok := s.tracker.getGRPCPeer(key); ok {
		event.RemoteNs = clientNs
		event.RemotePod = clientWorkload
	}
}

func (s *Service) rememberGRPCPeer(event *nefiv1.TraceEvent) {
	var serverNs, serverWorkload, clientNs, clientWorkload string

	switch event.Direction {
	case 0: // local client SEND request -> remote server
		serverNs = event.RemoteNs
		serverWorkload = aggregator.WorkloadName(event.RemotePod)
		clientNs = event.Namespace
		clientWorkload = aggregator.WorkloadName(event.PodName)
	case 1: // local server RECV request <- remote client
		serverNs = event.Namespace
		serverWorkload = aggregator.WorkloadName(event.PodName)
		clientNs = event.RemoteNs
		clientWorkload = aggregator.WorkloadName(event.RemotePod)
	default:
		return
	}

	s.tracker.setGRPCPeer(grpcPeerKey{
		ServerNs:       serverNs,
		ServerWorkload: serverWorkload,
		StreamID:       event.GrpcStreamId,
	}, clientNs, clientWorkload)
}

// enrichHTTP는 HTTP 이벤트의 payload를 파싱해 메타데이터 필드를 채운다.
// agent-side metadata가 이미 있으면 payload fallback parser를 건너뛴다.
//
// 요청 이벤트: method/path를 connTracker에 저장.
// 응답 이벤트: connTracker에서 같은 연결의 method/path를 꺼내 채움.
func (s *Service) enrichHTTP(event *nefiv1.TraceEvent) {
	if event.Protocol != 1 {
		return
	}
	if hasHTTPMetadata(event) {
		return
	}
	parsed := httpparse.Parse(event.Payload)
	if parsed == nil {
		return
	}

	key := connKey{PodName: event.PodName, PID: event.Pid, FD: event.Fd}

	if parsed.Method != "" {
		// 요청 이벤트: 이후 응답과 매핑하기 위해 캐시에 저장
		s.tracker.set(key, parsed.Method, parsed.Path, event.TimestampNs)
		event.HttpMethod = parsed.Method
		event.HttpPath = parsed.Path
		event.HttpContentType = parsed.ContentType
		return
	}

	if parsed.StatusCode > 0 {
		// 응답 이벤트: 같은 연결의 요청 메타데이터를 꺼내 채움
		event.HttpStatus = parsed.StatusCode
		event.HttpContentType = parsed.ContentType
		if method, path, reqTs, ok := s.tracker.pop(key); ok {
			event.HttpMethod = method
			event.HttpPath = path
			if reqTs > 0 && event.TimestampNs >= reqTs {
				event.LatencyNs = event.TimestampNs - reqTs
			}
		}
	}
}

func hasHTTPMetadata(event *nefiv1.TraceEvent) bool {
	return event.HttpMethod != "" ||
		event.HttpPath != "" ||
		event.HttpStatus != 0 ||
		event.HttpContentType != "" ||
		event.LatencyNs != 0
}

func hasGRPCMetadata(event *nefiv1.TraceEvent) bool {
	return event.GrpcPath != "" ||
		event.GrpcStatus != 0 ||
		event.GrpcStreamId != 0 ||
		event.LatencyNs != 0
}
