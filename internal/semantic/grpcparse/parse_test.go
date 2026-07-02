package grpcparse

import (
	"strings"
	"testing"
)

func TestParseHeader(t *testing.T) {
	name, value := ParseHeader([]byte(":path\x00/pkg.Service/Call\x00"))
	if name != ":path" || value != "/pkg.Service/Call" {
		t.Fatalf("ParseHeader = %q/%q, want :path//pkg.Service/Call", name, value)
	}
}

func TestParseHeaderWithoutValue(t *testing.T) {
	name, value := ParseHeader([]byte(":path"))
	if name != ":path" || value != "" {
		t.Fatalf("ParseHeader = %q/%q, want :path/empty", name, value)
	}
}

func TestParseHeaderIgnoresMalformedExtraSegments(t *testing.T) {
	name, value := ParseHeader([]byte(":path\x00/pkg.Service/Call\x00secret-token"))
	if name != ":path" || value != "/pkg.Service/Call" {
		t.Fatalf("ParseHeader = %q/%q, want :path//pkg.Service/Call", name, value)
	}
}

func TestParseStatus(t *testing.T) {
	for _, tc := range []struct {
		value string
		want  int32
	}{
		{value: "0", want: 0},
		{value: "14", want: 14},
		{value: "", want: StatusUnknown},
		{value: "ok", want: StatusUnknown},
		{value: "0x", want: StatusUnknown},
		{value: "17", want: StatusUnknown},
		{value: "18", want: StatusUnknown},
	} {
		if got := ParseStatus(tc.value); got != tc.want {
			t.Fatalf("ParseStatus(%q) = %d, want %d", tc.value, got, tc.want)
		}
	}
}

func TestSanitizePath(t *testing.T) {
	longPath := "/" + strings.Repeat("a", MaxPathLength+8)

	cases := []struct {
		name string
		path string
		want string
	}{
		{name: "valid", path: "/pkg.Service/Call", want: "/pkg.Service/Call"},
		{name: "query stripped", path: "/pkg.Service/Call?token=secret", want: "/pkg.Service/Call"},
		{name: "invalid relative", path: "pkg.Service/Call", want: ""},
		{name: "empty", path: "", want: ""},
	}
	for _, tc := range cases {
		if got := SanitizePath(tc.path); got != tc.want {
			t.Fatalf("%s: SanitizePath(%q) = %q, want %q", tc.name, tc.path, got, tc.want)
		}
	}

	got := SanitizePath(longPath)
	if len(got) <= MaxPathLength || got[len(got)-3:] != "..." {
		t.Fatalf("long path was not capped: len=%d value=%q", len(got), got)
	}
}
