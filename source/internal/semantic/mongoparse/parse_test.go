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

func bsonStringCommand(command string, collection string, database string, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, bsonTypeString)
	body = append(body, []byte(command)...)
	body = append(body, 0)
	body = binary.LittleEndian.AppendUint32(body, uint32(len(collection)+1))
	body = append(body, []byte(collection)...)
	body = append(body, 0)
	if database != "" {
		body = append(body, bsonTypeString)
		body = append(body, []byte("$db")...)
		body = append(body, 0)
		body = binary.LittleEndian.AppendUint32(body, uint32(len(database)+1))
		body = append(body, []byte(database)...)
		body = append(body, 0)
	}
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
	body = append(body, bsonStringCommand(command, collection, "nefi", trailingSecret)...)
	return mongoHeader(opMsg, 1, 0, body)
}

func opMsgDocumentSequence(identifier string, docs ...[]byte) []byte {
	section := make([]byte, 4)
	section = append(section, []byte(identifier)...)
	section = append(section, 0)
	for _, doc := range docs {
		section = append(section, doc...)
	}
	binary.LittleEndian.PutUint32(section[0:4], uint32(len(section)))
	return append([]byte{opMsgSectionSeq}, section...)
}

func opMsgFrameWithSequenceBeforeBody(command string, collection string, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, opMsgDocumentSequence("documents", bsonStringCommand("ignored", "secret-doc", "", "secret-token"))...)
	body = append(body, opMsgSectionBody)
	body = append(body, bsonStringCommand(command, collection, "nefi", trailingSecret)...)
	return mongoHeader(opMsg, 11, 0, body)
}

func bsonStatusDocument(okValue int32, code int32, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, bsonTypeInt32)
	body = append(body, []byte("ok")...)
	body = append(body, 0)
	body = binary.LittleEndian.AppendUint32(body, uint32(okValue))
	if code != 0 {
		body = append(body, bsonTypeInt32)
		body = append(body, []byte("code")...)
		body = append(body, 0)
		body = binary.LittleEndian.AppendUint32(body, uint32(code))
	}
	if trailingSecret != "" {
		body = append(body, bsonTypeString)
		body = append(body, []byte("errmsg")...)
		body = append(body, 0)
		body = binary.LittleEndian.AppendUint32(body, uint32(len(trailingSecret)+1))
		body = append(body, []byte(trailingSecret)...)
		body = append(body, 0)
	}
	body = append(body, 0)
	binary.LittleEndian.PutUint32(body[0:4], uint32(len(body)))
	return body
}

func opMsgResponseFrame(requestID int32, responseTo int32, okValue int32, code int32, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, opMsgSectionBody)
	body = append(body, bsonStatusDocument(okValue, code, trailingSecret)...)
	return mongoHeader(opMsg, requestID, responseTo, body)
}

func opMsgResponseFrameWithSequenceBeforeBody(requestID int32, responseTo int32, okValue int32, code int32, trailingSecret string) []byte {
	body := make([]byte, 4)
	body = append(body, opMsgDocumentSequence("documents", bsonStringCommand("ignored", "secret-response-doc", "", "secret-token"))...)
	body = append(body, opMsgSectionBody)
	body = append(body, bsonStatusDocument(okValue, code, trailingSecret)...)
	return mongoHeader(opMsg, requestID, responseTo, body)
}

func TestParseOPMsgCommand(t *testing.T) {
	msg := Parse(opMsgFrame("find", "orders", "secret-token"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != "FIND" || msg.Resource != "collection:orders" ||
		msg.Command != "FIND" || msg.Database != "nefi" || msg.Collection != "orders" ||
		msg.Status != statusObserved {
		t.Fatalf("message = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-token") {
		t.Fatalf("resource leaked document value: %q", msg.Resource)
	}
	if msg.RequestID != 1 || msg.ResponseTo != 0 || msg.IsResponse {
		t.Fatalf("header = requestID:%d responseTo:%d response:%v", msg.RequestID, msg.ResponseTo, msg.IsResponse)
	}
	attrs := Attributes(msg)
	if attrs["database"] != "nefi" || attrs["collection"] != "orders" {
		t.Fatalf("attributes = %+v", attrs)
	}
}

func TestParseOPMsgSkipsDocumentSequenceBeforeBody(t *testing.T) {
	msg := Parse(opMsgFrameWithSequenceBeforeBody("find", "orders", "secret-command"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != "FIND" || msg.Resource != "collection:orders" ||
		msg.Command != "FIND" || msg.Database != "nefi" || msg.Collection != "orders" {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	for _, forbidden := range []string{"secret-doc", "secret-token", "secret-command"} {
		if strings.Contains(msg.Resource, forbidden) ||
			strings.Contains(msg.Command, forbidden) ||
			strings.Contains(msg.Collection, forbidden) ||
			strings.Contains(attrs["collection"], forbidden) {
			t.Fatalf("document sequence leaked %q: msg=%+v attrs=%+v", forbidden, msg, attrs)
		}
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

func TestParseOPMsgResponseStatusOK(t *testing.T) {
	msg := Parse(opMsgResponseFrame(8, 7, 1, 0, "secret-response"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.IsResponse || msg.RequestID != 8 || msg.ResponseTo != 7 ||
		msg.Status != statusOK || msg.StatusCode != 0 || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-response") || strings.Contains(msg.Status, "secret-response") {
		t.Fatalf("response leaked document value: %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["command"] != "RESPONSE" || attrs["status"] != statusOK {
		t.Fatalf("attributes = %+v", attrs)
	}
}

func TestParseOPMsgResponseSkipsDocumentSequenceBeforeBody(t *testing.T) {
	msg := Parse(opMsgResponseFrameWithSequenceBeforeBody(8, 7, 1, 0, "secret-response"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.IsResponse || msg.RequestID != 8 || msg.ResponseTo != 7 ||
		msg.Status != statusOK || msg.StatusCode != 0 || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
	attrs := Attributes(msg)
	for _, forbidden := range []string{"secret-response-doc", "secret-token", "secret-response"} {
		if strings.Contains(msg.Resource, forbidden) ||
			strings.Contains(msg.Status, forbidden) ||
			strings.Contains(attrs["status"], forbidden) {
			t.Fatalf("document sequence leaked %q: msg=%+v attrs=%+v", forbidden, msg, attrs)
		}
	}
}

func TestParseOPMsgResponseStatusError(t *testing.T) {
	msg := Parse(opMsgResponseFrame(8, 7, 0, 13, "secret-response"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.IsResponse || msg.Status != statusError || msg.StatusCode != 13 || !msg.Error {
		t.Fatalf("response = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-response") || strings.Contains(msg.Status, "secret-response") {
		t.Fatalf("response leaked document value: %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["command"] != "RESPONSE" || attrs["status"] != statusError {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(attrs["status"], "secret-response") {
		t.Fatalf("attributes leaked document value: %+v", attrs)
	}
}

func TestParseOPReplyResponseStatusOK(t *testing.T) {
	msg := Parse(mongoHeader(opReply, 10, 7, make([]byte, opReplyMinBodyLen)))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.IsResponse || msg.ResponseTo != 7 || msg.Status != statusOK || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
}

func TestParseCompressedFramesAreUnsupported(t *testing.T) {
	if msg := Parse(mongoHeader(opCompressed, 3, 0, []byte{1, 2, 3, 4})); msg != nil {
		t.Fatalf("compressed request Parse() = %+v, want nil", msg)
	}

	if msg := Parse(mongoHeader(opCompressed, 4, 3, []byte{1, 2, 3, 4})); msg != nil {
		t.Fatalf("compressed response Parse() = %+v, want nil", msg)
	}
}

func TestParseRejectsMalformedHeaders(t *testing.T) {
	if msg := Parse([]byte{1, 2, 3}); msg != nil {
		t.Fatalf("short header Parse() = %+v, want nil", msg)
	}

	payload := make([]byte, 16)
	binary.LittleEndian.PutUint32(payload[0:4], 15)
	binary.LittleEndian.PutUint32(payload[12:16], uint32(opMsg))
	if msg := Parse(payload); msg != nil {
		t.Fatalf("short declared message length Parse() = %+v, want nil", msg)
	}

	binary.LittleEndian.PutUint32(payload[0:4], 0xffffffff)
	if msg := Parse(payload); msg != nil {
		t.Fatalf("negative declared message length Parse() = %+v, want nil", msg)
	}
}

func TestParseRejectsMalformedOPMsgBody(t *testing.T) {
	body := make([]byte, 4)
	body = append(body, 0x7f) // unknown OP_MSG section kind
	if msg := Parse(mongoHeader(opMsg, 4, 0, body)); msg != nil {
		t.Fatalf("unknown section kind Parse() = %+v, want nil", msg)
	}

	body = make([]byte, 4)
	body = append(body, opMsgSectionBody)
	body = binary.LittleEndian.AppendUint32(body, 4) // invalid BSON document length
	if msg := Parse(mongoHeader(opMsg, 5, 0, body)); msg != nil {
		t.Fatalf("invalid BSON body Parse() = %+v, want nil", msg)
	}

	body = make([]byte, 4)
	body = append(body, opMsgSectionSeq)
	body = binary.LittleEndian.AppendUint32(body, 4) // invalid document sequence size
	if msg := Parse(mongoHeader(opMsg, 6, 0, body)); msg != nil {
		t.Fatalf("invalid document sequence Parse() = %+v, want nil", msg)
	}
}

func TestParseRejectsMalformedOPMsgResponse(t *testing.T) {
	body := make([]byte, 4)
	body = append(body, opMsgSectionBody)
	body = binary.LittleEndian.AppendUint32(body, 4) // invalid BSON document length
	if msg := Parse(mongoHeader(opMsg, 8, 7, body)); msg != nil {
		t.Fatalf("invalid BSON response Parse() = %+v, want nil", msg)
	}

	body = make([]byte, 4)
	body = append(body, 0x7f) // unknown OP_MSG section kind
	if msg := Parse(mongoHeader(opMsg, 9, 7, body)); msg != nil {
		t.Fatalf("unknown response section kind Parse() = %+v, want nil", msg)
	}
}

func TestParseRejectsShortOPReplyResponse(t *testing.T) {
	if msg := Parse(mongoHeader(opReply, 10, 7, make([]byte, opReplyMinBodyLen-1))); msg != nil {
		t.Fatalf("short OP_REPLY Parse() = %+v, want nil", msg)
	}
}
