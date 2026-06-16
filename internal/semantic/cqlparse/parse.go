// Package cqlparse extracts metadata-only Cassandra CQL protocol summaries.
package cqlparse

import (
	"encoding/binary"
	"strconv"

	"github.com/gihongjo/nefi/internal/semantic/sqlparse"
)

const cqlHeaderLen = 9

const (
	opError         = 0x00
	opStartup       = 0x01
	opReady         = 0x02
	opAuthenticate  = 0x03
	opOptions       = 0x05
	opSupported     = 0x06
	opQuery         = 0x07
	opResult        = 0x08
	opPrepare       = 0x09
	opExecute       = 0x0a
	opRegister      = 0x0b
	opEvent         = 0x0c
	opBatch         = 0x0d
	opAuthChallenge = 0x0e
	opAuthResponse  = 0x0f
	opAuthSuccess   = 0x10
)

type Message struct {
	Request  *Request
	Response *Response
}

type Request struct {
	StreamID  int16
	Operation string
	Resource  string
	Truncated bool
}

type Response struct {
	StreamID   int16
	Status     string
	StatusCode int32
	Error      bool
	Truncated  bool
}

// Parse returns metadata for Cassandra native protocol frames. It never returns
// raw CQL text or bind values.
func Parse(payload []byte) *Message {
	if len(payload) < cqlHeaderLen {
		return nil
	}
	version := payload[0] & 0x7f
	isResponse := (payload[0] & 0x80) != 0
	if version < 3 || version > 5 {
		return nil
	}
	if payload[1]&0xf0 != 0 {
		return nil
	}
	streamID := int16(binary.BigEndian.Uint16(payload[2:4]))
	opcode := payload[4]
	declared := int(int32(binary.BigEndian.Uint32(payload[5:9])))
	if declared < 0 {
		return nil
	}
	end := cqlHeaderLen + declared
	truncated := false
	if end > len(payload) {
		end = len(payload)
		truncated = true
	}
	body := payload[cqlHeaderLen:end]
	if isResponse {
		resp := parseResponse(streamID, opcode, body, truncated)
		if resp == nil {
			return nil
		}
		return &Message{Response: resp}
	}
	req := parseRequest(streamID, opcode, body, truncated)
	if req == nil {
		return nil
	}
	return &Message{Request: req}
}

func parseRequest(streamID int16, opcode byte, body []byte, truncated bool) *Request {
	switch opcode {
	case opQuery:
		summary, t := summarizeLongString(body, truncated)
		if summary == nil {
			return nil
		}
		return &Request{StreamID: streamID, Operation: summary.Operation, Resource: summary.Resource, Truncated: summary.Truncated || t}
	case opPrepare:
		summary, t := summarizeLongString(body, truncated)
		if summary == nil {
			return nil
		}
		return &Request{StreamID: streamID, Operation: "PREPARE", Resource: summary.Resource, Truncated: summary.Truncated || t}
	case opExecute:
		return &Request{StreamID: streamID, Operation: "EXECUTE", Resource: "prepared", Truncated: truncated}
	case opBatch:
		return &Request{StreamID: streamID, Operation: "BATCH", Resource: "batch", Truncated: truncated}
	case opStartup, opOptions, opRegister, opAuthResponse:
		return nil
	default:
		return nil
	}
}

func parseResponse(streamID int16, opcode byte, body []byte, truncated bool) *Response {
	switch opcode {
	case opError:
		code := int32(1)
		if len(body) >= 4 {
			code = int32(binary.BigEndian.Uint32(body[:4]))
		}
		return &Response{StreamID: streamID, Status: "ERROR_" + strconv.Itoa(int(code)), StatusCode: code, Error: true, Truncated: truncated}
	case opResult, opReady, opSupported, opAuthenticate, opEvent, opAuthChallenge, opAuthSuccess:
		return &Response{StreamID: streamID, Status: "OK", StatusCode: 0, Truncated: truncated}
	default:
		return nil
	}
}

func summarizeLongString(body []byte, truncated bool) (*sqlparse.Summary, bool) {
	if len(body) < 4 {
		return nil, true
	}
	n := int(int32(binary.BigEndian.Uint32(body[:4])))
	if n <= 0 {
		return nil, false
	}
	start := 4
	end := start + n
	if end > len(body) {
		end = len(body)
		truncated = true
	}
	return sqlparse.Summarize(body[start:end], truncated), truncated
}
