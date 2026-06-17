// Package pgsqlparse extracts metadata-only PostgreSQL protocol summaries.
package pgsqlparse

import (
	"encoding/binary"

	"github.com/gihongjo/nefi/internal/semantic/sqlparse"
)

const pgMessageHeaderLen = 5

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

// Parse returns metadata for PostgreSQL simple query or Parse requests and
// completion or error responses. It does not expose SQL text, statement names,
// or bind values.
func Parse(payload []byte) *Message {
	if len(payload) < pgMessageHeaderLen {
		return nil
	}
	if req := parseRequest(payload); req != nil {
		return &Message{Request: req}
	}
	if resp := parseResponse(payload); resp != nil {
		return &Message{Response: resp}
	}
	return nil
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
	query := payload[queryStart:end]
	command := "QUERY"
	switch typ {
	case 'Q':
	case 'P':
		var ok bool
		query, ok = parseQueryFromParseBody(query)
		if !ok {
			return nil
		}
		command = "PARSE"
	default:
		return nil
	}
	summary := sqlparse.Summarize(query, truncated)
	if summary == nil {
		return nil
	}
	return &Request{
		Operation:   summary.Operation,
		Fingerprint: summary.Fingerprint,
		Resource:    summary.Resource,
		Command:     command,
		Table:       summary.Table,
		Truncated:   summary.Truncated,
	}
}

func parseQueryFromParseBody(body []byte) ([]byte, bool) {
	_, next, ok := readNullString(body, 0)
	if !ok {
		return nil, false
	}
	query, _, ok := readNullString(body, next)
	return query, ok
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
