package pgsqlparse

import (
	"encoding/binary"
	"strings"
	"testing"
)

func pgMessage(typ byte, body []byte) []byte {
	payload := make([]byte, 5+len(body))
	payload[0] = typ
	binary.BigEndian.PutUint32(payload[1:5], uint32(4+len(body)))
	copy(payload[5:], body)
	return payload
}

func pgParseBody(statementName string, query string) []byte {
	body := make([]byte, 0, len(statementName)+len(query)+4)
	body = append(body, []byte(statementName)...)
	body = append(body, 0)
	body = append(body, []byte(query)...)
	body = append(body, 0)
	body = binary.BigEndian.AppendUint16(body, 0)
	return body
}

func TestParseSimpleQueryRequest(t *testing.T) {
	msg := Parse(pgMessage('Q', []byte("SELECT * FROM accounts WHERE id = 123 AND token = 'secret'\x00")))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "QUERY" || req.Operation != "SELECT" || !strings.HasPrefix(req.Resource, "query:") {
		t.Fatalf("request = %+v", req)
	}
	if req.Table != "accounts" {
		t.Fatalf("table = %q, want accounts", req.Table)
	}
	for _, forbidden := range []string{"accounts", "secret", "123"} {
		if strings.Contains(req.Resource, forbidden) || strings.Contains(req.Fingerprint, forbidden) {
			t.Fatalf("request leaked %q: %+v", forbidden, req)
		}
	}
}

func TestParseExtendedParseRequest(t *testing.T) {
	msg := Parse(pgMessage('P', pgParseBody("stmt-secret-name", "INSERT INTO accounts VALUES (1, 'secret-token')")))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "PARSE" || req.Operation != "INSERT" || !strings.HasPrefix(req.Resource, "query:") {
		t.Fatalf("request = %+v", req)
	}
	if req.Table != "accounts" {
		t.Fatalf("table = %q, want accounts", req.Table)
	}
	for _, forbidden := range []string{"stmt-secret-name", "secret-token", "secret", "1"} {
		if strings.Contains(req.Resource, forbidden) ||
			strings.Contains(req.Fingerprint, forbidden) ||
			strings.Contains(req.Command, forbidden) {
			t.Fatalf("request leaked %q: %+v", forbidden, req)
		}
	}
}

func TestParseCommandCompleteResponse(t *testing.T) {
	msg := Parse(pgMessage('C', []byte("SELECT 1\x00")))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseParseCompleteResponse(t *testing.T) {
	msg := Parse(pgMessage('1', nil))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseErrorResponseSQLState(t *testing.T) {
	msg := Parse(pgMessage('E', []byte("SERROR\x00C23505\x00Mduplicate key\x00\x00")))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "23505" || !msg.Response.Error || msg.Response.StatusCode != 1 {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseRejectsMalformedResponses(t *testing.T) {
	cases := map[string][]byte{
		"empty command complete":          pgMessage('C', nil),
		"unterminated command complete":   pgMessage('C', []byte("SELECT 1")),
		"empty command complete tag":      pgMessage('C', []byte("\x00")),
		"unterminated error field":        pgMessage('E', []byte("C23505")),
		"missing final error terminator":  pgMessage('E', []byte("C23505\x00")),
		"missing error sqlstate":          pgMessage('E', []byte("SERROR\x00\x00")),
		"empty error response field list": pgMessage('E', []byte("\x00")),
		"parse complete with body":        pgMessage('1', []byte{0}),
		"parse missing statement nul":     pgMessage('P', []byte("stmt")),
		"parse missing query nul":         pgMessage('P', []byte("stmt\x00SELECT 1")),
	}
	for name, payload := range cases {
		if msg := Parse(payload); msg != nil {
			t.Fatalf("%s: Parse() = %+v, want nil", name, msg)
		}
	}
}

func TestParseSkipsEmptyQueryResponse(t *testing.T) {
	if msg := Parse(pgMessage('I', nil)); msg != nil {
		t.Fatalf("Parse() = %+v, want nil", msg)
	}
}

func TestParseTruncatedSimpleQuery(t *testing.T) {
	payload := pgMessage('Q', []byte("INSERT INTO events VALUES (1)\x00"))
	binary.BigEndian.PutUint32(payload[1:5], uint32(len(payload)+20))
	msg := Parse(payload)
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	if !msg.Request.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}

func TestParseSimpleQueryCapsTableMetadata(t *testing.T) {
	longTable := strings.Repeat("tenant_", 30)
	msg := Parse(pgMessage('Q', []byte("SELECT * FROM "+longTable+" WHERE token = 'secret'\x00")))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	if !msg.Request.Truncated || !strings.HasSuffix(msg.Request.Table, "...") {
		t.Fatalf("table/truncated = %q/%v", msg.Request.Table, msg.Request.Truncated)
	}
	if strings.Contains(msg.Request.Resource, longTable) || strings.Contains(msg.Request.Table, "secret") {
		t.Fatalf("request leaked raw query data: %+v", msg.Request)
	}
}
