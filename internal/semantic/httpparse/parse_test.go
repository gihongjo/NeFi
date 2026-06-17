package httpparse_test

import (
	"strings"
	"testing"

	"github.com/gihongjo/nefi/internal/semantic/httpparse"
)

func TestParseRequest(t *testing.T) {
	payload := []byte("GET /api/users?page=1 HTTP/1.1\r\nHost: example.com\r\nContent-Type: application/json; charset=utf-8\r\n\r\n")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if r.Method != "GET" {
		t.Errorf("method: got %q, want GET", r.Method)
	}
	if r.Path != "/api/users" {
		t.Errorf("path: got %q, want /api/users", r.Path)
	}
	if strings.Contains(r.Path, "page=1") {
		t.Fatalf("path leaked query string: %q", r.Path)
	}
	if r.ContentType != "application/json" {
		t.Errorf("content-type: got %q, want application/json", r.ContentType)
	}
	if r.StatusCode != 0 {
		t.Errorf("status: got %d, want 0", r.StatusCode)
	}
}

func TestParseResponse(t *testing.T) {
	payload := []byte("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 42\r\n\r\n{}")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if r.StatusCode != 200 {
		t.Errorf("status: got %d, want 200", r.StatusCode)
	}
	if r.ContentType != "application/json" {
		t.Errorf("content-type: got %q, want application/json", r.ContentType)
	}
	if r.Method != "" {
		t.Errorf("method: got %q, want empty", r.Method)
	}
}

func TestParseResponse500(t *testing.T) {
	payload := []byte("HTTP/1.1 500 Internal Server Error\r\nContent-Type: text/plain\r\n\r\nerror")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if r.StatusCode != 500 {
		t.Errorf("status: got %d, want 500", r.StatusCode)
	}
}

func TestParseNonHTTP(t *testing.T) {
	payload := []byte("\x16\x03\x01\x00\x00") // TLS handshake
	r := httpparse.Parse(payload)
	if r != nil {
		t.Errorf("expected nil for non-HTTP payload, got %+v", r)
	}
}

func TestParseRequestLineFallbackStripsQuery(t *testing.T) {
	payload := []byte("GET /fallback?token=secret HTTP/1.1")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if r.Path != "/fallback" {
		t.Fatalf("path = %q, want /fallback", r.Path)
	}
	if strings.Contains(r.Path, "secret") {
		t.Fatalf("path leaked query string: %q", r.Path)
	}
}

func TestParseAbsoluteFormRequestStripsQuery(t *testing.T) {
	payload := []byte("GET http://example.com/api/users?token=secret HTTP/1.1\r\nHost: example.com\r\n\r\n")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if r.Path != "/api/users" {
		t.Fatalf("path = %q, want /api/users", r.Path)
	}
}

func TestParseCapsLongPath(t *testing.T) {
	payload := []byte("GET /" + strings.Repeat("tenant-", 80) + "?token=secret HTTP/1.1\r\nHost: example.com\r\n\r\n")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if len(r.Path) <= 256 || !strings.HasSuffix(r.Path, "...") {
		t.Fatalf("path was not capped: len=%d path=%q", len(r.Path), r.Path)
	}
	if strings.Contains(r.Path, "secret") {
		t.Fatalf("path leaked query string: %q", r.Path)
	}
}

func TestParsePostRequest(t *testing.T) {
	payload := []byte("POST /api/login HTTP/1.1\r\nHost: example.com\r\nContent-Type: application/json\r\nContent-Length: 30\r\n\r\n{\"username\":\"user\",\"password\":\"x\"}")
	r := httpparse.Parse(payload)
	if r == nil {
		t.Fatal("expected non-nil result")
	}
	if r.Method != "POST" {
		t.Errorf("method: got %q, want POST", r.Method)
	}
	if r.Path != "/api/login" {
		t.Errorf("path: got %q, want /api/login", r.Path)
	}
}
