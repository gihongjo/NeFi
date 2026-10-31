//go:build linux && nefi_lifecycle_repro

package main

import (
	"testing"

	agentgrpc "github.com/gihongjo/nefi/internal/agent/grpc"
	"github.com/gihongjo/nefi/internal/model"
	"golang.org/x/net/http2/hpack"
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

type lifecycleExchange struct {
	name              string
	protocol          model.Protocol
	request, response []byte
	metadataKind      string
}

func lifecycleExchanges() []lifecycleExchange {
	cases := []lifecycleExchange{
		{"http", model.ProtoHTTP, []byte("GET /old.connection HTTP/1.1\r\nHost: example.test\r\n\r\n"), []byte("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"), "http"},
		{"dns", model.ProtoDNS, dnsSemanticPayload(7, 0x0100, "old.example", 1), dnsSemanticPayload(7, 0x8180, "old.example", 1), "dns"},
		{"redis", model.ProtoRedis, []byte("*2\r\n$3\r\nGET\r\n$3\r\nold\r\n"), []byte("$2\r\nok\r\n"), "semantic"},
		{"postgresql", model.ProtoPgSQL, pgSemanticMessage('Q', []byte("SELECT id FROM old_table\x00")), pgSemanticMessage('C', []byte("SELECT 1\x00")), "semantic"},
		{"mysql", model.ProtoMySQL, mysqlSemanticPacket(append([]byte{0x03}, []byte("SELECT id FROM old_table")...)), mysqlSemanticPacketWithSeq(1, []byte{0, 0, 0}), "semantic"},
		{"kafka", model.ProtoKafka, kafkaSemanticProduceRequest(7, "old-topic"), kafkaSemanticProduceResponse(7, "old-topic", 0), "semantic"},
		{"nats", model.ProtoNATS, []byte("PUB svc.old _INBOX.reused 4\r\nping\r\n"), []byte("MSG _INBOX.reused sid-1 2\r\nok\r\n"), "semantic"},
		{"mongodb", model.ProtoMongo, mongoSemanticOPMsgWithIDs(7, 0, "find", "old_collection", ""), mongoSemanticOPMsgResponse(8, 7, 1, 0, ""), "semantic"},
		{"cassandra", model.ProtoCQL, cqlSemanticFrame(false, 7, 0x07, cqlSemanticLongString("SELECT id FROM old_keyspace.old_table")), cqlSemanticFrame(true, 7, 0x08, []byte{0, 0, 0, 1}), "semantic"},
		{"grpc-http2", model.ProtoHTTP2,
			buildSemanticHeadersFrame(9, 0x04, []hpack.HeaderField{{Name: ":method", Value: "POST"}, {Name: ":path", Value: "/pkg.Old/Call"}, {Name: "content-type", Value: "application/grpc"}}),
			buildSemanticHeadersFrame(9, 0x05, []hpack.HeaderField{{Name: "grpc-status", Value: "0"}}), "grpc"},
		// This producer uses FD as stream ID, not as a real socket descriptor.
		{"grpc-decoded", model.ProtoGRPCHeader, []byte(":path\x00/pkg.Old/Call\x00"), []byte("grpc-status\x000\x00"), "grpc"},
	}
	for _, original := range cases {
		switch original.protocol {
		case model.ProtoHTTP, model.ProtoRedis, model.ProtoPgSQL, model.ProtoMySQL, model.ProtoHTTP2:
		default:
			continue
		}
		variant := original
		variant.name = "tls-" + variant.name
		variant.protocol = model.ProtoTLS
		if original.protocol == model.ProtoHTTP2 {
			variant.request = append(append([]byte{}, http2Preface...), variant.request...)
		}
		cases = append(cases, variant)
	}
	return cases
}

func runLifecycleExchange(tc lifecycleExchange, responsePeer string) agentgrpc.EventMetadata {
	e := newSemanticEnricher()
	req := dataEventWithPayload(tc.protocol, 100, 10, 200, tc.request)
	req.Direction, req.MsgType = 0, model.MsgRequest
	req.SetRemoteAddress("10.0.0.1")
	e.enrich(req, "client")
	resp := dataEventWithPayload(tc.protocol, 100, 10, 500, tc.response)
	resp.Direction, resp.MsgType = 1, model.MsgResponse
	resp.SetRemoteAddress(responsePeer)
	return e.enrich(resp, "client")
}

func TestReproStatefulNewConnection(t *testing.T) {
	for _, tc := range lifecycleExchanges() {
		t.Run(tc.name, func(t *testing.T) {
			if !t.Run("same-connection-control", func(t *testing.T) {
				if got := runLifecycleExchange(tc, "10.0.0.1"); got.LatencyNs != 300 {
					t.Fatalf("fixture did not exercise normal correlation: %+v", got)
				}
			}) {
				return
			}
			for _, peer := range []string{"10.0.0.1", "10.0.0.2"} {
				t.Run("new-connection-"+peer, func(t *testing.T) {
					// Capture currently cannot encode that these are different
					// lifetimes. Same-peer inputs are deliberately indistinguishable
					// from the control; the fix must add trustworthy evidence.
					got := runLifecycleExchange(tc, peer)
					leaked := got.LatencyNs != 0
					switch tc.metadataKind {
					case "http":
						leaked = leaked || got.HTTPPath != "" || got.HTTPMethod != ""
					case "grpc":
						leaked = leaked || got.GRPCPath != ""
					case "semantic":
						leaked = leaked || model.IsCompletedSemanticResult(uint32(got.SemanticResult))
						// An unmatched DNS response can carry its own question/status;
						// only its inferred request latency is forbidden here.
					}
					if leaked {
						t.Fatalf("cross-lifetime correlation: latency_ns=%d http_path=%q grpc_path=%q result=%d operation=%q resource=%q",
							got.LatencyNs, got.HTTPPath, got.GRPCPath, got.SemanticResult, got.SemanticOperation, got.SemanticResource)
					}
				})
			}
		})
	}
}

func lifecyclePreparedFixture(t *testing.T, protocol model.Protocol) (*semanticEnricher, string) {
	t.Helper()
	e := newSemanticEnricher()
	feed := func(ts uint64, direction uint8, payload []byte) agentgrpc.EventMetadata {
		ev := dataEventWithPayload(protocol, 100, 10, ts, payload)
		ev.Direction = direction
		if direction == 0 {
			ev.MsgType = model.MsgRequest
		} else {
			ev.MsgType = model.MsgResponse
		}
		ev.SetRemoteAddress("10.0.0.1")
		return e.enrich(ev, "client")
	}
	var md agentgrpc.EventMetadata
	switch protocol {
	case model.ProtoMySQL:
		md = feed(100, 0, mysqlSemanticPacket(append([]byte{0x16}, []byte("SELECT id FROM old_table")...)))
		feed(200, 1, mysqlSemanticPacketWithSeq(1, mysqlSemanticStmtPrepareOK(7)))
		if len(e.mysqlPrepared) != 1 {
			t.Fatal("fixture did not cache MySQL statement")
		}
	case model.ProtoPgSQL:
		md = feed(100, 0, pgSemanticMessage('P', pgSemanticParseBody("old-statement", "SELECT id FROM old_table")))
		feed(200, 1, pgSemanticMessage('1', nil))
		feed(300, 0, pgSemanticMessage('B', pgSemanticBindBody("old-portal", "old-statement")))
		feed(400, 1, pgSemanticMessage('2', nil))
		if len(e.pgStatements) != 1 || len(e.pgPortals) != 1 {
			t.Fatal("fixture did not cache PostgreSQL statement/portal")
		}
	case model.ProtoCQL:
		md = feed(100, 0, cqlSemanticFrame(false, 7, 0x09, cqlSemanticLongString("SELECT id FROM old_keyspace.old_table")))
		feed(200, 1, cqlSemanticFrame(true, 7, 0x08, cqlSemanticPreparedResultBody("old-prepared-id")))
		if len(e.cqlPrepared) != 1 {
			t.Fatal("fixture did not cache CQL statement")
		}
	default:
		t.Fatal("unsupported prepared fixture protocol")
	}
	if md.SemanticResource == "" || md.SemanticAttributes["table"] != "old_table" {
		t.Fatalf("fixture did not capture prepared metadata: %+v", md)
	}
	return e, md.SemanticResource
}

func lifecyclePreparedExecute(e *semanticEnricher, protocol model.Protocol, peer string) agentgrpc.EventMetadata {
	var payload []byte
	switch protocol {
	case model.ProtoMySQL:
		payload = mysqlSemanticPacket(mysqlSemanticStmtExecuteBody(7, "value"))
	case model.ProtoPgSQL:
		payload = pgSemanticMessage('E', pgSemanticExecuteBody("old-portal"))
	case model.ProtoCQL:
		payload = cqlSemanticFrame(false, 7, 0x0A, cqlSemanticExecuteBody("old-prepared-id", "value"))
	}
	ev := dataEventWithPayload(protocol, 100, 10, 500, payload)
	ev.MsgType = model.MsgRequest
	ev.SetRemoteAddress(peer)
	return e.enrich(ev, "client")
}

func TestReproPreparedStateNewConnection(t *testing.T) {
	for _, protocol := range []model.Protocol{model.ProtoMySQL, model.ProtoPgSQL, model.ProtoCQL} {
		t.Run(protocol.String(), func(t *testing.T) {
			if !t.Run("same-connection-control", func(t *testing.T) {
				e, resource := lifecyclePreparedFixture(t, protocol)
				got := lifecyclePreparedExecute(e, protocol, "10.0.0.1")
				if got.SemanticResource != resource || got.SemanticAttributes["table"] != "old_table" {
					t.Fatalf("fixture did not exercise prepared lookup: %+v", got)
				}
			}) {
				return
			}
			for _, peer := range []string{"10.0.0.1", "10.0.0.2"} {
				t.Run("new-connection-"+peer, func(t *testing.T) {
					e, resource := lifecyclePreparedFixture(t, protocol)
					got := lifecyclePreparedExecute(e, protocol, peer)
					if got.SemanticResource == resource || got.SemanticAttributes["table"] == "old_table" {
						t.Fatalf("new connection inherited prepared metadata: operation=%q resource=%q table=%q",
							got.SemanticOperation, got.SemanticResource, got.SemanticAttributes["table"])
					}
				})
			}
		})
	}
}
