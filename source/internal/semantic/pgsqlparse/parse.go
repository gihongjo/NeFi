// Package pgsqlparse extracts metadata-only PostgreSQL protocol summaries.
package pgsqlparse

import (
	"encoding/binary"
	"hash/fnv"

	"github.com/gihongjo/nefi/internal/semantic/sqlparse"
)

const pgMessageHeaderLen = 5

type Message struct {
	Request  *Request
	Response *Response
}

type Request struct {
	Operation       string
	Fingerprint     string
	Resource        string
	Command         string
	Table           string
	StatementKey    uint64
	HasStatementKey bool
	PortalKey       uint64
	HasPortalKey    bool
	Control         bool
	Truncated       bool
}

type Response struct {
	Status     string
	StatusCode int32
	Error      bool
	Truncated  bool
}

// Parse returns metadata for PostgreSQL simple query, Parse, and Execute
// requests plus completion or error responses. It does not expose SQL text,
// statement names, portal names, or bind values.
func Parse(payload []byte) *Message {
	if len(payload) < pgMessageHeaderLen {
		return nil
	}
	if req := ParseRequest(payload); req != nil {
		return &Message{Request: req}
	}
	if resp := ParseResponse(payload); resp != nil {
		return &Message{Response: resp}
	}
	return nil
}

// ParseRequest returns PostgreSQL frontend request metadata only.
func ParseRequest(payload []byte) *Request {
	return parseRequest(payload)
}

// ParseResponse returns PostgreSQL backend response metadata only.
func ParseResponse(payload []byte) *Response {
	return parseResponse(payload)
}

func parseRequest(payload []byte) *Request {
	if len(payload) < pgMessageHeaderLen {
		return nil
	}
	typ := payload[0]
	declared := int(binary.BigEndian.Uint32(payload[1:5]))
	if declared < 5 {
		return nil
	}
	end := 1 + declared
	truncated := false
	if end > len(payload) {
		end = len(payload)
		truncated = true
	}
	queryStart := pgMessageHeaderLen
	if queryStart >= end {
		return nil
	}
	body := payload[queryStart:end]
	query := body
	command := "QUERY"
	var statementKey uint64
	hasStatementKey := false
	var portalKey uint64
	switch typ {
	case 'Q':
	case 'P':
		var ok bool
		query, statementKey, ok = parseParseBody(body)
		if !ok {
			return nil
		}
		command = "PARSE"
		hasStatementKey = true
	case 'B':
		portalKey, statementKey, ok := parseBindBody(body, truncated)
		if !ok {
			return nil
		}
		return &Request{
			Command:         "BIND",
			StatementKey:    statementKey,
			HasStatementKey: true,
			PortalKey:       portalKey,
			HasPortalKey:    true,
			Control:         true,
			Truncated:       truncated,
		}
	case 'E':
		var ok bool
		portalKey, ok = parseExecuteBody(body, truncated)
		if !ok {
			return nil
		}
		return &Request{
			Operation:    "EXECUTE",
			Resource:     "prepared",
			Command:      "EXECUTE",
			PortalKey:    portalKey,
			HasPortalKey: true,
			Truncated:    truncated,
		}
	default:
		return nil
	}
	summary := sqlparse.Summarize(query, truncated)
	if summary == nil {
		return nil
	}
	return &Request{
		Operation:       summary.Operation,
		Fingerprint:     summary.Fingerprint,
		Resource:        summary.Resource,
		Command:         command,
		Table:           summary.Table,
		StatementKey:    statementKey,
		HasStatementKey: hasStatementKey,
		Truncated:       summary.Truncated,
	}
}

func parseParseBody(body []byte) ([]byte, uint64, bool) {
	statementName, next, ok := readNullString(body, 0)
	if !ok {
		return nil, 0, false
	}
	query, _, ok := readNullString(body, next)
	return query, stableKey(statementName), ok
}

func parseBindBody(body []byte, truncated bool) (uint64, uint64, bool) {
	portalName, next, ok := readNullString(body, 0)
	if !ok {
		return 0, 0, false
	}
	statementName, next, ok := readNullString(body, next)
	if !ok || next+2 > len(body) {
		if truncated && ok {
			return stableKey(portalName), stableKey(statementName), true
		}
		return 0, 0, false
	}
	return stableKey(portalName), stableKey(statementName), true
}

func parseExecuteBody(body []byte, truncated bool) (uint64, bool) {
	portalName, next, ok := readNullString(body, 0)
	if !ok {
		return 0, false
	}
	if next+4 == len(body) {
		return stableKey(portalName), true
	}
	if truncated && next+4 > len(body) {
		return stableKey(portalName), true
	}
	return 0, false
}

func stableKey(value []byte) uint64 {
	h := fnv.New64a()
	_, _ = h.Write(value)
	return h.Sum64()
}

func readNullString(body []byte, off int) ([]byte, int, bool) {
	if off >= len(body) {
		return nil, off, false
	}
	for i := off; i < len(body); i++ {
		if body[i] == 0 {
			return body[off:i], i + 1, true
		}
	}
	return nil, len(body), false
}

func parseResponse(payload []byte) *Response {
	for off := 0; off+pgMessageHeaderLen <= len(payload); {
		typ := payload[off]
		declared := int(binary.BigEndian.Uint32(payload[off+1 : off+5]))
		if declared < 4 {
			return nil
		}
		end := off + 1 + declared
		truncated := false
		if end > len(payload) {
			end = len(payload)
			truncated = true
		}
		body := payload[off+pgMessageHeaderLen : end]
		switch typ {
		case '1':
			if len(body) != 0 {
				return nil
			}
			return &Response{Status: "OK", Truncated: truncated}
		case '2':
			if len(body) != 0 {
				return nil
			}
			return &Response{Status: "OK", Truncated: truncated}
		case 'C':
			if !validCommandComplete(body) {
				return nil
			}
			return &Response{Status: "OK", Truncated: truncated}
		case 'E':
			status, ok := sqlState(body)
			if !ok {
				return nil
			}
			return &Response{Status: status, StatusCode: 1, Error: true, Truncated: truncated}
		}
		if truncated {
			return nil
		}
		off = end
	}
	return nil
}

func validCommandComplete(body []byte) bool {
	return len(body) > 1 && body[len(body)-1] == 0
}

func sqlState(body []byte) (string, bool) {
	state := ""
	for i := 0; i < len(body); {
		fieldType := body[i]
		i++
		if fieldType == 0 {
			return state, state != ""
		}
		start := i
		for i < len(body) && body[i] != 0 {
			i++
		}
		if i >= len(body) {
			return "", false
		}
		value := string(body[start:i])
		i++
		if fieldType == 'C' {
			state = value
		}
	}
	return "", false
}
