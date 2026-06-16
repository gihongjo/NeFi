package amqpparse

import (
	"encoding/binary"
	"strings"
	"testing"
)

func amqpFrame(channel uint16, body []byte) []byte {
	payload := make([]byte, 7+len(body)+1)
	payload[0] = frameMethod
	binary.BigEndian.PutUint16(payload[1:3], channel)
	binary.BigEndian.PutUint32(payload[3:7], uint32(len(body)))
	copy(payload[7:], body)
	payload[len(payload)-1] = 0xce
	return payload
}

func amqpShortString(s string) []byte {
	out := make([]byte, 1+len(s))
	out[0] = byte(len(s))
	copy(out[1:], s)
	return out
}

func amqpMethodBody(methodID uint16, args []byte) []byte {
	body := make([]byte, 4, 4+len(args))
	binary.BigEndian.PutUint16(body[0:2], classBasic)
	binary.BigEndian.PutUint16(body[2:4], methodID)
	body = append(body, args...)
	return body
}

func publishFrame(exchange string, routingKey string) []byte {
	args := make([]byte, 2)
	args = append(args, amqpShortString(exchange)...)
	args = append(args, amqpShortString(routingKey)...)
	args = append(args, 0)
	return amqpFrame(1, amqpMethodBody(methodPublish, args))
}

func deliverFrame(exchange string, routingKey string) []byte {
	args := amqpShortString("consumer-a")
	args = binary.BigEndian.AppendUint64(args, 10)
	args = append(args, 0)
	args = append(args, amqpShortString(exchange)...)
	args = append(args, amqpShortString(routingKey)...)
	return amqpFrame(2, amqpMethodBody(methodDeliver, args))
}

func TestParseBasicPublish(t *testing.T) {
	msg := Parse(publishFrame("events", "tenant.order.created"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationPublish || msg.Resource != "routing:tenant.order.created" ||
		msg.Exchange != "events" || msg.RoutingKey != "tenant.order.created" ||
		msg.Channel != 1 || msg.Status != statusObserved || msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["exchange"] != "events" || attrs["routing_key"] != "tenant.order.created" || attrs["channel"] != "1" {
		t.Fatalf("attributes = %+v", attrs)
	}
}

func TestParseBasicDeliver(t *testing.T) {
	msg := Parse(deliverFrame("events", "tenant.order.created"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationDeliver || msg.Resource != "routing:tenant.order.created" ||
		msg.Channel != 2 || msg.Status != statusObserved {
		t.Fatalf("message = %+v", msg)
	}
}

func TestParseDoesNotReadBodyFrame(t *testing.T) {
	payload := []byte{3, 0, 1, 0, 0, 0, 14}
	payload = append(payload, []byte("secret-payload")...)
	payload = append(payload, 0xce)
	if msg := Parse(payload); msg != nil {
		t.Fatalf("Parse() = %+v, want nil", msg)
	}
}

func TestParseRejectsInvalidFrameEnd(t *testing.T) {
	payload := publishFrame("events", "orders")
	payload[len(payload)-1] = 0
	if msg := Parse(payload); msg != nil {
		t.Fatalf("Parse() = %+v, want nil", msg)
	}
}

func TestParseCapsRoutingKey(t *testing.T) {
	longKey := strings.Repeat("tenant.", 30)
	msg := Parse(publishFrame("events", longKey))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.Truncated || !strings.HasSuffix(msg.RoutingKey, "...") || len(msg.RoutingKey) > maxAMQPFieldLen+3 {
		t.Fatalf("routing/truncated = %q/%v", msg.RoutingKey, msg.Truncated)
	}
}

func TestParseTruncatedFrame(t *testing.T) {
	payload := publishFrame("events", "orders")
	payload = payload[:len(payload)-3]
	msg := Parse(payload)
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}
