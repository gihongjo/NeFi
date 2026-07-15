package mysqlparse

import (
	"strings"
	"testing"
)

func mysqlPacket(body []byte) []byte {
	return mysqlPacketWithSeq(0, body)
}

func mysqlPacketWithSeq(sequenceID byte, body []byte) []byte {
	payload := make([]byte, 4+len(body))
	payload[0] = byte(len(body))
	payload[1] = byte(len(body) >> 8)
	payload[2] = byte(len(body) >> 16)
	payload[3] = sequenceID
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

func TestParseBodyOnlyCOMQueryRequest(t *testing.T) {
	body := append([]byte{mysqlCommandQuery}, []byte("SELECT id FROM demo_items WHERE id = 1")...)
	msg := Parse(body)
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_QUERY" || req.Operation != "SELECT" || req.Table != "demo_items" {
		t.Fatalf("request = %+v", req)
	}
	if !req.Truncated {
		t.Fatal("Truncated = false, want true for body-only request")
	}
}

func TestParseCOMQueryRequestWithNonZeroSequence(t *testing.T) {
	body := append([]byte{mysqlCommandQuery}, []byte("INSERT INTO demo_items (id, note) VALUES (1, 'nefi')")...)
	msg := Parse(mysqlPacketWithSeq(1, body))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_QUERY" || req.Operation != "INSERT" || req.Table != "demo_items" {
		t.Fatalf("request = %+v", req)
	}
}

func TestParseCOMQueryRequestWithNULPrefix(t *testing.T) {
	body := append([]byte{mysqlCommandQuery, 0}, []byte("SELECT id FROM demo_items WHERE id = 1;")...)
	msg := Parse(mysqlPacket(body))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_QUERY" || req.Operation != "SELECT" || req.Table != "demo_items" {
		t.Fatalf("request = %+v", req)
	}
}

func TestParseCOMStmtPrepareRequest(t *testing.T) {
	body := append([]byte{mysqlCommandStmtPrep}, []byte("INSERT INTO accounts VALUES (1, 'secret-token')")...)
	msg := Parse(mysqlPacket(body))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_STMT_PREPARE" || req.Operation != "INSERT" || !strings.HasPrefix(req.Resource, "query:") {
		t.Fatalf("request = %+v", req)
	}
	if req.Table != "accounts" {
		t.Fatalf("table = %q, want accounts", req.Table)
	}
	for _, forbidden := range []string{"secret", "token", "1"} {
		if strings.Contains(req.Resource, forbidden) || strings.Contains(req.Fingerprint, forbidden) {
			t.Fatalf("request leaked %q: %+v", forbidden, req)
		}
	}
}

func TestParseCOMStmtExecuteRequest(t *testing.T) {
	body := append([]byte{
		mysqlCommandStmtExec,
		0x44, 0x33, 0x22, 0x11,
		0x00,
		0x01, 0x00, 0x00, 0x00,
		0x00,
		0x01,
	}, []byte("secret-bind-value")...)
	msg := Parse(mysqlPacket(body))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_STMT_EXECUTE" || req.Operation != "EXECUTE" || req.Resource != "prepared" ||
		!req.HasStatementID || req.StatementID != 0x11223344 || req.Control || req.Table != "" {
		t.Fatalf("request = %+v", req)
	}
	for _, forbidden := range []string{"secret", "bind", "11223344"} {
		if strings.Contains(req.Resource, forbidden) ||
			strings.Contains(req.Fingerprint, forbidden) ||
			strings.Contains(req.Command, forbidden) ||
			strings.Contains(req.Table, forbidden) {
			t.Fatalf("request leaked %q: %+v", forbidden, req)
		}
	}
}

func TestParseCOMStmtCloseControlRequest(t *testing.T) {
	msg := Parse(mysqlPacket([]byte{
		mysqlCommandStmtClose,
		0x44, 0x33, 0x22, 0x11,
	}))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_STMT_CLOSE" || !req.Control ||
		!req.HasStatementID || req.StatementID != 0x11223344 ||
		req.Operation != "" || req.Resource != "" || req.Table != "" {
		t.Fatalf("request = %+v", req)
	}
}

func TestParseCOMStmtPrepareOKResponseStatementID(t *testing.T) {
	msg := Parse(mysqlPacketWithSeq(1, []byte{
		mysqlOKPacket,
		0x44, 0x33, 0x22, 0x11,
		0x00, 0x00,
		0x00, 0x00,
		0x00,
		0x00, 0x00,
	}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error ||
		!msg.Response.HasStatementID || msg.Response.StatementID != 0x11223344 {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseOKResponse(t *testing.T) {
	msg := Parse(mysqlPacketWithSeq(1, []byte{mysqlOKPacket, 0, 0}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
	if msg.Response.HasStatementID {
		t.Fatalf("HasStatementID = true for generic OK response: %+v", msg.Response)
	}
}

func TestParseBodyOnlyOKResponse(t *testing.T) {
	msg := Parse([]byte{mysqlOKPacket, 0, 0})
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error || !msg.Response.Truncated {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseERRResponse(t *testing.T) {
	msg := Parse(mysqlPacketWithSeq(1, []byte{mysqlERRPacket, 0x62, 0x04, '#', '2', '3', '0', '0', '0'}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "23000" || msg.Response.StatusCode != 1122 || !msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseResultsetHeaderAsSuccess(t *testing.T) {
	msg := Parse(mysqlPacketWithSeq(1, []byte{0x01}))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "OK" || msg.Response.Error {
		t.Fatalf("response = %+v", msg.Response)
	}
}

func TestParseLengthEncodedResultsetHeaderAsSuccess(t *testing.T) {
	cases := map[string][]byte{
		"2-byte": {0xfc, 0x01, 0x00},
		"8-byte": {0xfe, 0x01, 0x00, 0x00, 0x00, 0x00,
			0x00, 0x00, 0x00},
	}
	for name, body := range cases {
		msg := Parse(mysqlPacketWithSeq(1, body))
		if msg == nil || msg.Response == nil {
			t.Fatalf("%s: Parse() = %+v, want response", name, msg)
		}
		if msg.Response.Status != "OK" || msg.Response.Error {
			t.Fatalf("%s: response = %+v", name, msg.Response)
		}
	}
}

func TestParseRejectsMalformedResponses(t *testing.T) {
	cases := map[string][]byte{
		"short ok":               {mysqlOKPacket, 0},
		"short err":              {mysqlERRPacket, 0x62},
		"short sqlstate err":     {mysqlERRPacket, 0x62, 0x04, '#', '2'},
		"short eof":              {mysqlEOFPacket, 0, 0, 0},
		"null resultset header":  {0xfb},
		"short 2-byte resultset": {0xfc, 1},
		"short 3-byte resultset": {0xfd, 1, 0},
		"short 8-byte resultset": {0xfe, 1, 0, 0, 0, 0, 0, 0},
		"zero resultset header":  {0x00},
		"empty response payload": {},
	}
	for name, body := range cases {
		if msg := Parse(mysqlPacketWithSeq(1, body)); msg != nil {
			t.Fatalf("%s: Parse() = %+v, want nil", name, msg)
		}
	}
}

func TestParseShortCOMStmtExecuteRequestIsIgnored(t *testing.T) {
	msg := Parse(mysqlPacket([]byte{0x17, 0, 0, 0, 1}))
	if msg != nil {
		t.Fatalf("Parse() = %+v, want nil", msg)
	}
}

func TestParseTruncatedCOMStmtExecuteKeepsStatementMetadata(t *testing.T) {
	payload := mysqlPacket([]byte{
		mysqlCommandStmtExec,
		0x44, 0x33, 0x22, 0x11,
	})
	payload[0] = 10
	msg := Parse(payload)
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "COM_STMT_EXECUTE" || req.Operation != "EXECUTE" ||
		req.Resource != "prepared" || !req.HasStatementID || req.StatementID != 0x11223344 ||
		!req.Truncated || req.Control || req.Table != "" {
		t.Fatalf("request = %+v", req)
	}
	for _, forbidden := range []string{"11223344", "secret", "bind"} {
		if strings.Contains(req.Resource, forbidden) ||
			strings.Contains(req.Fingerprint, forbidden) ||
			strings.Contains(req.Command, forbidden) ||
			strings.Contains(req.Table, forbidden) {
			t.Fatalf("request leaked %q: %+v", forbidden, req)
		}
	}
}

func TestParseBodyOnlyShortCOMStmtExecuteIsIgnored(t *testing.T) {
	msg := Parse([]byte{
		mysqlCommandStmtExec,
		0x44, 0x33, 0x22, 0x11,
	})
	if msg != nil {
		t.Fatalf("Parse() = %+v, want nil", msg)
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
