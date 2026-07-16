package model

import "testing"

func TestCanonicalRemoteAddress(t *testing.T) {
	tests := []struct {
		name       string
		remoteAddr string
		remoteIP   uint32
		want       string
	}{
		{name: "ipv4 legacy", remoteIP: 0x0a64c111, want: "10.100.193.17"},
		{name: "canonical ipv4", remoteAddr: " 10.100.193.17 ", want: "10.100.193.17"},
		{name: "canonical ipv6", remoteAddr: "2001:0db8:0:0::1", want: "2001:db8::1"},
		{name: "unmap ipv4", remoteAddr: "::ffff:10.100.193.17", want: "10.100.193.17"},
		{name: "invalid falls back", remoteAddr: "not-an-ip", remoteIP: 0x7f000001, want: "127.0.0.1"},
		{name: "zone falls back", remoteAddr: "fe80::1%eth0", remoteIP: 0x7f000001, want: "127.0.0.1"},
		{name: "unspecified falls back", remoteAddr: "::", remoteIP: 0x7f000001, want: "127.0.0.1"},
		{name: "unknown", want: ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := CanonicalRemoteAddress(tt.remoteAddr, tt.remoteIP); got != tt.want {
				t.Fatalf("CanonicalRemoteAddress(%q, %#x) = %q, want %q", tt.remoteAddr, tt.remoteIP, got, tt.want)
			}
		})
	}
}
