// Package mysqlparse extracts metadata-only MySQL protocol summaries.
package mysqlparse

import (
	"encoding/binary"

	"github.com/gihongjo/nefi/internal/semantic/sqlparse"
)

const (
	mysqlHeaderLen        = 4
	mysqlCommandQuery     = 0x03
	mysqlCommandStmtPrep  = 0x16
	mysqlCommandStmtExec  = 0x17
	mysqlCommandStmtClose = 0x19
	mysqlOKPacket         = 0x00
	mysqlERRPacket        = 0xff
	mysqlEOFPacket        = 0xfe
)

type Message struct {
	Request  *Request
	Response *Response
}

type Request struct {
	Operation      string
	Fingerprint    string
	Resource       string
	Command        string
	Table          string
	StatementID    uint32
	HasStatementID bool
	Control        bool
	Truncated      bool
}

type Response struct {
	Status         string
	StatusCode     int32
	Error          bool
	StatementID    uint32
	HasStatementID bool
	Truncated      bool
}

// Parse returns metadata for MySQL query/statement requests and first response
// packets. It never exposes SQL text, statement ids, or bind values.
func Parse(payload []byte) *Message {
	body, sequenceID, truncated, ok := packetBody(payload)
	if ok && len(body) > 0 {
		if sequenceID == 0 {
			if req := parseRequest(body, truncated, truncated); req != nil {
				return &Message{Request: req}
			}
			return nil
		}
		if looksLikeBodyOnlyRequest(body) {
			if req := parseRequest(body, truncated, truncated); req != nil {
				return &Message{Request: req}
			}
		}
		if !(truncated && looksLikeBodyOnlyRequest(payload)) {
			if resp := parseResponse(body, truncated); resp != nil {
				return &Message{Response: resp}
			}
		}
	}

	// Some client/server implementations split the 4-byte MySQL packet header
	// and body into separate syscalls. BPF can still infer MySQL from the saved
	// header, but user space may receive only the body. Treat such candidates as
	// truncated and parse only metadata-safe command/status fields.
	if req := parseRequest(payload, true, false); req != nil {
		return &Message{Request: req}
	}
	if looksLikeBodyOnlyResponse(payload) {
		if resp := parseResponse(payload, true); resp != nil {
			return &Message{Response: resp}
		}
	}
	return nil
}

func looksLikeBodyOnlyRequest(payload []byte) bool {
	if len(payload) == 0 {
		return false
	}
	switch payload[0] {
	case mysqlCommandQuery, mysqlCommandStmtPrep, mysqlCommandStmtExec, mysqlCommandStmtClose:
		return true
	default:
		return false
	}
}

func looksLikeBodyOnlyResponse(payload []byte) bool {
	if len(payload) == 0 {
		return false
	}
	switch payload[0] {
	case mysqlOKPacket:
		return len(payload) != mysqlHeaderLen
	case mysqlERRPacket:
		return len(payload) >= 3
	case mysqlEOFPacket:
		return len(payload) >= 9
	default:
		return len(payload) < mysqlHeaderLen && validResultsetHeader(payload)
	}
}

func packetBody(payload []byte) ([]byte, byte, bool, bool) {
	if len(payload) < mysqlHeaderLen {
		return nil, 0, false, false
	}
	declared := int(payload[0]) | int(payload[1])<<8 | int(payload[2])<<16
	if declared <= 0 {
		return nil, 0, false, false
	}
	sequenceID := payload[3]
	end := mysqlHeaderLen + declared
	truncated := false
	if end > len(payload) {
		end = len(payload)
		truncated = true
	}
	if end <= mysqlHeaderLen {
		return nil, sequenceID, truncated, false
	}
	return payload[mysqlHeaderLen:end], sequenceID, truncated, true
}

func parseRequest(body []byte, truncated bool, allowPartialStmtExecute bool) *Request {
	if len(body) == 0 {
		return nil
	}
	command := body[0]
	if command == mysqlCommandStmtClose {
		if len(body) < 5 {
			return nil
		}
		return &Request{
			Command:        "COM_STMT_CLOSE",
			StatementID:    binary.LittleEndian.Uint32(body[1:5]),
			HasStatementID: true,
			Control:        true,
			Truncated:      truncated,
		}
	}
	if command == mysqlCommandStmtExec {
		if len(body) < 10 {
			if !allowPartialStmtExecute || len(body) < 5 {
				return nil
			}
			return &Request{
				Operation:      "EXECUTE",
				Resource:       "prepared",
				Command:        "COM_STMT_EXECUTE",
				StatementID:    binary.LittleEndian.Uint32(body[1:5]),
				HasStatementID: true,
				Truncated:      true,
			}
		}
		return &Request{
			Operation:      "EXECUTE",
			Resource:       "prepared",
			Command:        "COM_STMT_EXECUTE",
			StatementID:    binary.LittleEndian.Uint32(body[1:5]),
			HasStatementID: true,
			Truncated:      truncated,
		}
	}
	if command != mysqlCommandQuery && command != mysqlCommandStmtPrep {
		return nil
	}
	if len(body) < 2 {
		return nil
	}
	query := body[1:]
	// Some live MySQL client paths include a single NUL byte between the
	// COM_QUERY/COM_STMT_PREPARE command and SQL text. Treat it as framing
	// padding, not as part of the query, so trimSQLInput does not stop early.
	if len(query) > 0 && query[0] == 0 {
		query = query[1:]
	}
	summary := sqlparse.Summarize(query, truncated)
	if summary == nil {
		return nil
	}
	commandLabel := "COM_QUERY"
	if command == mysqlCommandStmtPrep {
		commandLabel = "COM_STMT_PREPARE"
	}
	return &Request{
		Operation:   summary.Operation,
		Fingerprint: summary.Fingerprint,
		Resource:    summary.Resource,
		Command:     commandLabel,
		Table:       summary.Table,
		Truncated:   summary.Truncated,
	}
}

func parseResponse(body []byte, truncated bool) *Response {
	switch body[0] {
	case mysqlERRPacket:
		if len(body) < 3 {
			return nil
		}
		statusCode := int32(binary.LittleEndian.Uint16(body[1:3]))
		status := "ERROR"
		if len(body) > 3 && body[3] == '#' {
			if len(body) < 9 {
				return nil
			}
			status = string(body[4:9])
		}
		return &Response{Status: status, StatusCode: statusCode, Error: true, Truncated: truncated}
	case mysqlOKPacket:
		if len(body) < 3 {
			return nil
		}
		resp := &Response{Status: "OK", Truncated: truncated}
		if statementID, ok := prepareOKStatementID(body); ok {
			resp.StatementID = statementID
			resp.HasStatementID = true
		}
		return resp
	case mysqlEOFPacket:
		// EOF packets terminate resultset metadata/rows and are not the first
		// response packet for a query. A 0xfe packet with 9+ bytes is instead a
		// length-encoded resultset header.
		if len(body) < 9 {
			return nil
		}
		return &Response{Status: "OK", Truncated: truncated}
	default:
		// SELECT and SHOW usually start with a resultset header packet instead of
		// OK. Treat the first non-error packet after a pending query as successful.
		if !validResultsetHeader(body) {
			return nil
		}
		return &Response{Status: "OK", Truncated: truncated}
	}
}

func prepareOKStatementID(body []byte) (uint32, bool) {
	if len(body) < 12 || body[0] != mysqlOKPacket {
		return 0, false
	}
	return binary.LittleEndian.Uint32(body[1:5]), true
}

func validResultsetHeader(body []byte) bool {
	if len(body) == 0 {
		return false
	}
	switch body[0] {
	case 0xfb:
		return false
	case 0xfc:
		return len(body) >= 3
	case 0xfd:
		return len(body) >= 4
	case 0xfe:
		return len(body) >= 9
	default:
		return body[0] > 0 && body[0] < 0xfb
	}
}
