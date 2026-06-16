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
	return amqpMethodBodyWithClass(classBasic, methodID, args)
}

func amqpMethodBodyWithClass(classID uint16, methodID uint16, args []byte) []byte {
	body := make([]byte, 4, 4+len(args))
	binary.BigEndian.PutUint16(body[0:2], classID)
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

func returnFrame(replyCode uint16, replyText string, exchange string, routingKey string) []byte {
	args := make([]byte, 0, 64)
	args = binary.BigEndian.AppendUint16(args, replyCode)
	args = append(args, amqpShortString(replyText)...)
	args = append(args, amqpShortString(exchange)...)
	args = append(args, amqpShortString(routingKey)...)
	return amqpFrame(1, amqpMethodBody(methodReturn, args))
}

func channelCloseFrame(replyCode uint16, replyText string, classID uint16, methodID uint16) []byte {
	args := make([]byte, 0, 32)
	args = binary.BigEndian.AppendUint16(args, replyCode)
	args = append(args, amqpShortString(replyText)...)
	args = binary.BigEndian.AppendUint16(args, classID)
	args = binary.BigEndian.AppendUint16(args, methodID)
	return amqpFrame(2, amqpMethodBodyWithClass(classChannel, methodChannelClose, args))
}

func connectionCloseFrame(replyCode uint16, replyText string, classID uint16, methodID uint16) []byte {
	args := make([]byte, 0, 32)
	args = binary.BigEndian.AppendUint16(args, replyCode)
	args = append(args, amqpShortString(replyText)...)
	args = binary.BigEndian.AppendUint16(args, classID)
	args = binary.BigEndian.AppendUint16(args, methodID)
	return amqpFrame(0, amqpMethodBodyWithClass(classConnection, methodConnectionClose, args))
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

func TestParseBasicReturnError(t *testing.T) {
	msg := Parse(returnFrame(312, "NO_ROUTE secret-token", "events", "tenant.order.created"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationReturn || msg.Resource != "routing:tenant.order.created" ||
		msg.Exchange != "events" || msg.RoutingKey != "tenant.order.created" ||
		msg.Channel != 1 || msg.Status != "RETURN_312" || msg.StatusCode != 312 ||
		!msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["status"] != "RETURN_312" || attrs["status_code"] != "312" {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(msg.Resource, "secret-token") || strings.Contains(attrs["status"], "secret-token") {
		t.Fatalf("return leaked reply text: message=%+v attrs=%+v", msg, attrs)
	}
}

func TestParseChannelCloseError(t *testing.T) {
	msg := Parse(channelCloseFrame(404, "NOT_FOUND secret-token", classBasic, methodPublish))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationChannelClose || msg.Resource != "channel:close" ||
		msg.Channel != 2 || msg.Status != "ERROR_404" || msg.StatusCode != 404 ||
		msg.CloseClass != classBasic || msg.CloseMethod != methodPublish || !msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["close_class_id"] != "60" || attrs["close_method_id"] != "40" ||
		attrs["status"] != "ERROR_404" || attrs["status_code"] != "404" {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(msg.Resource, "secret-token") || strings.Contains(attrs["status"], "secret-token") {
		t.Fatalf("close leaked reply text: message=%+v attrs=%+v", msg, attrs)
	}
}

func TestParseConnectionCloseError(t *testing.T) {
	msg := Parse(connectionCloseFrame(320, "CONNECTION_FORCED secret-token", 0, 0))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationConnectionClose || msg.Resource != "connection:close" ||
		msg.Channel != 0 || msg.Status != "ERROR_320" || msg.StatusCode != 320 ||
		!msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-token") {
		t.Fatalf("connection close leaked reply text: message=%+v", msg)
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
