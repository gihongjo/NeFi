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
	Table       string
	Truncated   bool
}

type Response struct {
	Status     string
	StatusCode int32
	Error      bool
	Truncated  bool
}

// Parse returns metadata for PostgreSQL simple query requests and completion or
// error responses. It does not expose SQL text or bind values.
func Parse(payload []byte) *Message {
	if len(payload) < pgMessageHeaderLen {
		return nil
	}
	if req := parseSimpleQuery(payload); req != nil {
		return &Message{Request: req}
	}
	if resp := parseResponse(payload); resp != nil {
		return &Message{Response: resp}
	}
	return nil
}

func parseSimpleQuery(payload []byte) *Request {
	if payload[0] != 'Q' || len(payload) < pgMessageHeaderLen {
		return nil
	}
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
	summary := sqlparse.Summarize(payload[queryStart:end], truncated)
	if summary == nil {
		return nil
	}
	return &Request{
		Operation:   summary.Operation,
		Fingerprint: summary.Fingerprint,
		Resource:    summary.Resource,
		Table:       summary.Table,
		Truncated:   summary.Truncated,
	}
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
