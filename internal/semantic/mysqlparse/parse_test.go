package mysqlparse

import (
	"strings"
	"testing"
)

func mysqlPacket(body []byte) []byte {
	payload := make([]byte, 4+len(body))
	payload[0] = byte(len(body))
	payload[1] = byte(len(body) >> 8)
	payload[2] = byte(len(body) >> 16)
	copy(payload[4:], body)
	return payload
}

func TestParseCOMQueryRequest(t *testing.T) {
	body := append([]byte{mysqlCommandQuery}, []byte("SELECT * FROM accounts WHERE id = 123 AND token = 'secret'")...)
	msg := Parse(mysqlPacket(body))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_QUERY" || req.Operation != "SELECT" || !strings.HasPrefix(req.Resource, "query:") {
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

func TestParseOKResponse(t *testing.T) {
	msg := Parse(mysqlPacket([]byte{mysqlOKPacket, 0, 0}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseERRResponse(t *testing.T) {
	msg := Parse(mysqlPacket([]byte{mysqlERRPacket, 0x62, 0x04, '#', '2', '3', '0', '0', '0'}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "23000" || msg.Response.StatusCode != 1122 || !msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseResultsetHeaderAsSuccess(t *testing.T) {
	msg := Parse(mysqlPacket([]byte{0x01}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseTruncatedRequest(t *testing.T) {
	payload := mysqlPacket(append([]byte{mysqlCommandQuery}, []byte("INSERT INTO events VALUES (1)")...))
	payload[0] = byte(len(payload) + 20)
	msg := Parse(payload)
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	if !msg.Request.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}

func TestParseCOMQueryCapsTableMetadata(t *testing.T) {
	longTable := strings.Repeat("tenant_", 30)
	body := append([]byte{mysqlCommandQuery}, []byte("SELECT * FROM "+longTable+" WHERE token = 'secret'")...)
	msg := Parse(mysqlPacket(body))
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
