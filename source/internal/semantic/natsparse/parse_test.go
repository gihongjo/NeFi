package natsparse

import (
	"strings"
	"testing"
)

func TestParsePUB(t *testing.T) {
	msg := Parse([]byte("PUB tenant.orders 14\r\nsecret-payload\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationPublish || msg.Resource != "subject:tenant.orders" ||
		msg.Subject != "tenant.orders" || msg.Status != statusObserved || msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-payload") {
		t.Fatalf("resource leaked payload: %q", msg.Resource)
	}
	attrs := Attributes(msg)
	if attrs["direction"] != "producer" || attrs["subject"] != "tenant.orders" {
		t.Fatalf("attributes = %+v", attrs)
	}
}

func TestParseRequestReplyPUB(t *testing.T) {
	msg := Parse([]byte("PUB svc.lookup _INBOX.abc123 14\r\nsecret-payload\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationRequest || msg.Resource != "subject:svc.lookup" ||
		msg.Subject != "svc.lookup" || msg.ReplyTo != "_INBOX.abc123" ||
		msg.Status != statusObserved || msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["direction"] != "producer" || attrs["subject"] != "svc.lookup" ||
		attrs["reply_to"] != "_INBOX.abc123" {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(msg.Resource, "secret-payload") {
		t.Fatalf("resource leaked payload: %q", msg.Resource)
	}
}

func TestParseSkipsControlLinesBeforePUB(t *testing.T) {
	msg := Parse([]byte("CONNECT {}\r\nPING\r\nPUB tenant.orders 14\r\nsecret-payload\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationPublish || msg.Resource != "subject:tenant.orders" {
		t.Fatalf("message = %+v", msg)
	}
	if strings.Contains(msg.Resource, "secret-payload") {
		t.Fatalf("resource leaked payload: %q", msg.Resource)
	}
}

func TestParseDoesNotScanPastUnknownBodyFragment(t *testing.T) {
	input := []byte("secret-body-fragment\r\nPUB tenant.orders 14\r\nsecret-payload\r\n")
	if msg := Parse(input); msg != nil {
		t.Fatalf("Parse(body fragment) = %+v, want nil", msg)
	}
}

func TestParseSUB(t *testing.T) {
	msg := Parse([]byte("SUB tenant.orders workers sid-1\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationSubscribe || msg.Resource != "subject:tenant.orders" ||
		msg.Queue != "workers" {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["direction"] != "consumer" || attrs["subject"] != "tenant.orders" ||
		attrs["queue"] != "workers" {
		t.Fatalf("attributes = %+v", attrs)
	}
}

func TestParseMSG(t *testing.T) {
	msg := Parse([]byte("MSG tenant.orders sid-1 14\r\nsecret-payload\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationMessage || msg.Resource != "subject:tenant.orders" {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["direction"] != "consumer" || attrs["subject"] != "tenant.orders" {
		t.Fatalf("attributes = %+v", attrs)
	}
}

func TestParseMSGWithReplyTo(t *testing.T) {
	msg := Parse([]byte("MSG svc.lookup sid-1 _INBOX.abc123 14\r\nsecret-payload\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationMessage || msg.Resource != "subject:svc.lookup" ||
		msg.ReplyTo != "_INBOX.abc123" {
		t.Fatalf("message = %+v", msg)
	}
}

func TestParseSkipsInfoBeforeMSG(t *testing.T) {
	msg := Parse([]byte("INFO {\"server_id\":\"demo\"}\r\nMSG tenant.orders sid-1 14\r\nsecret-payload\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != operationMessage || msg.Resource != "subject:tenant.orders" {
		t.Fatalf("message = %+v", msg)
	}
}

func TestParseERR(t *testing.T) {
	msg := Parse([]byte("-ERR 'authorization violation'\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Operation != "ERROR" || msg.Status != statusError || msg.StatusCode != 1 || !msg.Error {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["command"] != "ERROR" || attrs["status"] != statusError {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(msg.Resource, "authorization") || strings.Contains(attrs["status"], "authorization") {
		t.Fatalf("error metadata leaked reply text: msg=%+v attrs=%+v", msg, attrs)
	}
}

func TestParseCapsSubject(t *testing.T) {
	longSubject := strings.Repeat("tenant.", 30)
	msg := Parse([]byte("PUB " + longSubject + " 0\r\n\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.Truncated || !strings.HasSuffix(msg.Subject, "...") || len(msg.Subject) > maxNATSSubjectLen+3 {
		t.Fatalf("subject/truncated = %q/%v", msg.Subject, msg.Truncated)
	}
}

func TestParseSanitizesSubjectMetadata(t *testing.T) {
	msg := Parse([]byte("PUB tenant/orders 0\r\n\r\n"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if msg.Subject != "tenant_orders" || msg.Resource != "subject:tenant_orders" {
		t.Fatalf("message = %+v", msg)
	}
	attrs := Attributes(msg)
	if attrs["subject"] != "tenant_orders" {
		t.Fatalf("attributes = %+v", attrs)
	}
	if strings.Contains(msg.Resource, "/") || strings.Contains(attrs["subject"], "/") {
		t.Fatalf("subject metadata kept forbidden slash: msg=%+v attrs=%+v", msg, attrs)
	}
}

func TestParseTruncatedLine(t *testing.T) {
	msg := Parse([]byte("PUB tenant.orders 14"))
	if msg == nil {
		t.Fatal("Parse() = nil")
	}
	if !msg.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}

func TestParseRejectsMalformedPubAndMsgLines(t *testing.T) {
	tests := [][]byte{
		[]byte("PUB tenant.orders not-a-size\r\nsecret-payload\r\n"),
		[]byte("PUB tenant.orders _INBOX.1 not-a-size\r\nsecret-payload\r\n"),
		[]byte("PUB tenant.orders _INBOX.1 14 extra\r\nsecret-payload\r\n"),
		[]byte("MSG tenant.orders sid-1 not-a-size\r\nsecret-payload\r\n"),
		[]byte("MSG tenant.orders sid-1 _INBOX.1 not-a-size\r\nsecret-payload\r\n"),
		[]byte("MSG tenant.orders sid-1 _INBOX.1 14 extra\r\nsecret-payload\r\n"),
		[]byte("SUB tenant.orders queue sid-1 extra\r\n"),
	}
	for _, input := range tests {
		if msg := Parse(input); msg != nil {
			t.Fatalf("Parse(%q) = %+v, want nil", input, msg)
		}
	}
}
