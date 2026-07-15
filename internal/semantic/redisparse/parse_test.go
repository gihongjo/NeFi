package redisparse

import (
	"strings"
	"testing"
)

func TestParseRESPArrayRequestRedactsKeyAndValue(t *testing.T) {
	msg := Parse([]byte("*3\r\n$3\r\nSET\r\n$21\r\ncustomer:tenant-12345\r\n$18\r\nsecret-token-value\r\n"))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "SET" {
		t.Fatalf("Command = %q, want SET", req.Command)
	}
	if req.Resource != "key:len<=32" {
		t.Fatalf("Resource = %q", req.Resource)
	}
	if req.KeyCount != 1 || req.Truncated {
		t.Fatalf("key/truncated = %d/%v", req.KeyCount, req.Truncated)
	}
	for _, forbidden := range []string{"customer", "tenant", "12345", "secret", "token"} {
		if strings.Contains(req.Resource, forbidden) {
			t.Fatalf("resource leaked %q: %q", forbidden, req.Resource)
		}
	}
}

func TestParseInlineRequest(t *testing.T) {
	msg := Parse([]byte("GET nefi-demo\r\n"))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	if msg.Request.Command != "GET" || msg.Request.Resource != "key:len<=16" {
		t.Fatalf("request = %+v", msg.Request)
	}
}

func TestParseInlineRequestRedactsKeyAndValue(t *testing.T) {
	msg := Parse([]byte("SET customer:tenant-12345 secret-token-value\r\n"))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	req := msg.Request
	if req.Command != "SET" {
		t.Fatalf("Command = %q, want SET", req.Command)
	}
	if req.Resource != "key:len<=32" || req.KeyCount != 1 || req.Truncated {
		t.Fatalf("request = %+v", req)
	}
	for _, forbidden := range []string{"customer", "tenant", "12345", "secret", "token", "value"} {
		if strings.Contains(req.Resource, forbidden) {
			t.Fatalf("resource leaked %q: %q", forbidden, req.Resource)
		}
	}
}

func TestParseKeylessCommand(t *testing.T) {
	msg := Parse([]byte("PING\r\n"))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	if msg.Request.Command != "PING" || msg.Request.Resource != "(no-key)" || msg.Request.KeyCount != 0 {
		t.Fatalf("request = %+v", msg.Request)
	}
}

func TestParseRejectsKeyCommandWithoutKey(t *testing.T) {
	tests := map[string][]byte{
		"array":  []byte("*1\r\n$3\r\nGET\r\n"),
		"inline": []byte("GET\r\n"),
	}
	for name, input := range tests {
		t.Run(name, func(t *testing.T) {
			if msg := Parse(input); msg != nil {
				t.Fatalf("Parse(%q) = %+v, want nil", input, msg)
			}
		})
	}
}

func TestParseMultiKeyRequestUsesCountOnly(t *testing.T) {
	msg := Parse([]byte("*4\r\n$3\r\nDEL\r\n$5\r\nalpha\r\n$4\r\nbeta\r\n$5\r\ngamma\r\n"))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want request", msg)
	}
	if msg.Request.Command != "DEL" || msg.Request.Resource != "keys:3" || msg.Request.KeyCount != 3 {
		t.Fatalf("request = %+v", msg.Request)
	}
}

func TestParseRedisResponses(t *testing.T) {
	tests := []struct {
		name   string
		input  string
		status string
		err    bool
	}{
		{name: "simple ok", input: "+OK\r\n", status: "OK"},
		{name: "error", input: "-WRONGTYPE operation against a key\r\n", status: "WRONGTYPE", err: true},
		{name: "integer", input: ":1\r\n", status: "OK"},
		{name: "nil bulk", input: "$-1\r\n", status: "NIL"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			msg := Parse([]byte(tc.input))
			if msg == nil || msg.Response == nil {
				t.Fatalf("Parse() = %+v, want response", msg)
			}
			if msg.Response.Status != tc.status || msg.Response.Error != tc.err {
				t.Fatalf("response = %+v", msg.Response)
			}
		})
	}
}

func TestParseTruncatedBulkResponse(t *testing.T) {
	msg := Parse([]byte("$9\r\npartial"))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want truncated bulk response", msg)
	}
	if msg.Response.Status != "BULK" || !msg.Response.Truncated || msg.Response.Error {
		t.Fatalf("response = %+v, want truncated BULK", msg.Response)
	}
}

func TestParseRejectsMalformedRESP(t *testing.T) {
	tests := map[string][]byte{
		"invalid array count":    []byte("*x\r\n"),
		"negative array count":   []byte("*-1\r\n"),
		"invalid bulk length":    []byte("$abc\r\n"),
		"negative bulk length":   []byte("$-2\r\n"),
		"invalid integer":        []byte(":abc\r\n"),
		"invalid first bulk arg": []byte("*2\r\n$bad\r\nGET\r\n$3\r\nkey\r\n"),
	}
	for name, input := range tests {
		t.Run(name, func(t *testing.T) {
			if msg := Parse(input); msg != nil {
				t.Fatalf("Parse(%q) = %+v, want nil", input, msg)
			}
		})
	}
}

func TestParseTruncatedArrayRequest(t *testing.T) {
	msg := Parse([]byte("*3\r\n$3\r\nSET\r\n$9\r\npartial"))
	if msg == nil || msg.Request == nil {
		t.Fatalf("Parse() = %+v, want partial request", msg)
	}
	if msg.Request.Command != "SET" {
		t.Fatalf("Command = %q, want SET", msg.Request.Command)
	}
	if !msg.Request.Truncated {
		t.Fatal("Truncated = false, want true")
	}
	if strings.Contains(msg.Request.Resource, "partial") {
		t.Fatalf("resource leaked partial key: %q", msg.Request.Resource)
	}
}

func TestParseHeaderOnlyArrayIsIgnored(t *testing.T) {
	if msg := Parse([]byte("*3\r\n")); msg != nil {
		t.Fatalf("Parse() = %+v, want nil for header-only array", msg)
	}
}

func TestParseArrayResponseSummary(t *testing.T) {
	msg := Parse([]byte("*2\r\n+first\r\n+second\r\n"))
	if msg == nil || msg.Response == nil {
		t.Fatalf("Parse() = %+v, want response", msg)
	}
	if msg.Response.Status != "ARRAY" || !msg.Response.Truncated {
		t.Fatalf("response = %+v, want truncated ARRAY", msg.Response)
	}
}

func TestParseAmbiguousUnknownArrayIsIgnored(t *testing.T) {
	msg := Parse([]byte("*2\r\n$3\r\nfoo\r\n$3\r\nbar\r\n"))
	if msg != nil {
		t.Fatalf("Parse() = %+v, want nil", msg)
	}
}

func TestParseMonitorCommandIsIgnored(t *testing.T) {
	tests := [][]byte{
		[]byte("*1\r\n$7\r\nMONITOR\r\n"),
		[]byte("MONITOR\r\n"),
	}
	for _, input := range tests {
		if msg := Parse(input); msg != nil {
			t.Fatalf("Parse(%q) = %+v, want nil", input, msg)
		}
	}
}
