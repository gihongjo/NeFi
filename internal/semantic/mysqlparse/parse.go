// Package mysqlparse extracts metadata-only MySQL protocol summaries.
package mysqlparse

import (
	"encoding/binary"

	"github.com/gihongjo/nefi/internal/semantic/sqlparse"
)

const (
	mysqlHeaderLen       = 4
	mysqlCommandQuery    = 0x03
	mysqlCommandStmtPrep = 0x16
	mysqlCommandStmtExec = 0x17
	mysqlOKPacket        = 0x00
	mysqlERRPacket       = 0xff
	mysqlEOFPacket       = 0xfe
)

type Message struct {
	Request  *Request
	Response *Response
}

type Request struct {
	Operation   string
	Fingerprint string
	Resource    string
	Command     string
	Table       string
	Truncated   bool
}

type Response struct {
	Status     string
	StatusCode int32
	Error      bool
	Truncated  bool
}

// Parse returns metadata for MySQL query/statement requests and first response
// packets. It never exposes SQL text, statement ids, or bind values.
func Parse(payload []byte) *Message {
	body, sequenceID, truncated, ok := packetBody(payload)
	if !ok || len(body) == 0 {
		return nil
	}
	if sequenceID == 0 {
		if req := parseRequest(body, truncated); req != nil {
			return &Message{Request: req}
		}
		return nil
	}
	if resp := parseResponse(body, truncated); resp != nil {
		return &Message{Response: resp}
	}
	return nil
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

func parseRequest(body []byte, truncated bool) *Request {
	if len(body) == 0 {
		return nil
	}
	command := body[0]
	if command == mysqlCommandStmtExec {
		if len(body) < 10 {
			return nil
		}
		return &Request{
			Operation: "EXECUTE",
			Resource:  "prepared",
			Command:   "COM_STMT_EXECUTE",
			Truncated: truncated,
		}
	}
	if command != mysqlCommandQuery && command != mysqlCommandStmtPrep {
		return nil
	}
	if len(body) < 2 {
		return nil
	}
	summary := sqlparse.Summarize(body[1:], truncated)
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
		return &Response{Status: "OK", Truncated: truncated}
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
