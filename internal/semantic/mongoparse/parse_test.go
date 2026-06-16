package mongoparse

import (
	"encoding/binary"
	"strings"
	"testing"
)

func mongoHeader(opcode int32, requestID int32, responseTo int32, body []byte) []byte {
	payload := make([]byte, 16+len(body))
	binary.LittleEndian.PutUint32(payload[0:4], uint32(len(payload)))
	binary.LittleEndian.PutUint32(payload[4:8], uint32(requestID))
	binary.LittleEndian.PutUint32(payload[8:12], uint32(responseTo))
	binary.LittleEndian.PutUint32(payload[12:16], uint32(opcode))
	copy(payload[16:], body)
	return payload
}

func bsonStringCommand(command string, collection string, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, bsonTypeString)
	body = append(body, []byte(command)...)
	body = append(body, 0)
	body = binary.LittleEndian.AppendUint32(body, uint32(len(collection)+1))
	body = append(body, []byte(collection)...)
	body = append(body, 0)
	if trailingSecret != "" {
		body = append(body, bsonTypeString)
		body = append(body, []byte("filter")...)
		body = append(body, 0)
		body = binary.LittleEndian.AppendUint32(body, uint32(len(trailingSecret)+1))
		body = append(body, []byte(trailingSecret)...)
		body = append(body, 0)
	}
	body = append(body, 0)
	binary.LittleEndian.PutUint32(body[0:4], uint32(len(body)))
	return body
}

func opMsgFrame(command string, collection string, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, opMsgSectionBody)
	body = append(body, bsonStringCommand(command, collection, trailingSecret)...)
	return mongoHeader(opMsg, 1, 0, body)
}

func TestParseOPMsgCommand(t *testing.T) {
	msg := Parse(opMsgFrame("find", "orders", "secret-token"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != "FIND" || msg.Resource != "collection:orders" ||
		msg.Command != "FIND" || msg.Collection != "orders" || msg.Status != statusObserved {
		t.Fatalf("message = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-token") {
		t.Fatalf("resource leaked document value: %q", msg.Resource)
	}
}

func TestParseOPQueryCommandNamespace(t *testing.T) {
	body := make([]byte, 4)
	body = append(body, []byte("shop.orders")...)
	body = append(body, 0)
	body = binary.LittleEndian.AppendUint32(body, 0)
	body = binary.LittleEndian.AppendUint32(body, 1)
	msg := Parse(mongoHeader(opQuery, 2, 0, body))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != "QUERY" || msg.Resource != "collection:orders" ||
		msg.Database != "shop" || msg.Collection != "orders" {
		t.Fatalf("message = %+v", msg)
	}
}

func TestParseOPMsgTruncated(t *testing.T) {
	payload := opMsgFrame("insert", "orders", "")
	payload = payload[:len(payload)-3]
	msg := Parse(payload)
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}

func TestParseCapsCollectionName(t *testing.T) {
	longCollection := strings.Repeat("tenant_", 30)
	msg := Parse(opMsgFrame("find", longCollection, "secret-token"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.Truncated || !strings.HasSuffix(msg.Collection, "...") || len(msg.Collection) > maxMongoNameLen+3 {
		t.Fatalf("collection/truncated = %q/%v", msg.Collection, msg.Truncated)
	}
	if msg.Resource != "collection:"+msg.Collection {
		t.Fatalf("resource = %q, want capped collection resource", msg.Resource)
	}
	attrs := Attributes(msg)
	if attrs["collection"] != msg.Collection || attrs["truncated"] != "true" {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(msg.Resource, "secret-token") || strings.Contains(attrs["collection"], "secret-token") {
		t.Fatalf("metadata leaked document value: msg=%+v attrs=%+v", msg, attrs)
	}
}

func TestParseCompressedMarksTruncated(t *testing.T) {
	msg := Parse(mongoHeader(opCompressed, 3, 0, []byte{1, 2, 3, 4}))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != "COMPRESSED" || !msg.Truncated {
		t.Fatalf("message = %+v", msg)
	}
}
