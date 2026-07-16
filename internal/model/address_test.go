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
		{name: "unscoped link local falls back", remoteAddr: "fe80::1", remoteIP: 0x7f000001, want: "127.0.0.1"},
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

func TestAddressFieldsRoundTrip(t *testing.T) {
	tests := []struct {
		address    string
		family     uint8
		legacyIPv4 uint32
		want       string
	}{
		{address: "10.100.193.17", family: AddressFamilyIPv4, legacyIPv4: 0x0a64c111, want: "10.100.193.17"},
		{address: "2001:0db8::17", family: AddressFamilyIPv6, want: "2001:db8::17"},
	}
	for _, tt := range tests {
		family, raw, legacy, canonical := AddressFields(tt.address, 0)
		if family != tt.family || legacy != tt.legacyIPv4 || canonical != tt.want {
			t.Fatalf("AddressFields(%q) = family:%d legacy:%#x canonical:%q", tt.address, family, legacy, canonical)
		}
		if got := AddressFromBytes(family, raw, legacy); got != tt.want {
			t.Fatalf("AddressFromBytes(%q) = %q, want %q", tt.address, got, tt.want)
		}
	}
}

func TestDataEventSetRemoteAddress(t *testing.T) {
	ev := &DataEvent{RemoteIP: 0x0a000001}
	if !ev.SetRemoteAddress("2001:0db8::17") {
		t.Fatalf("SetRemoteAddress rejected IPv6")
	}
	if ev.RemoteIP != 0 || ev.RemoteFamily != AddressFamilyIPv6 || ev.RemoteAddressString() != "2001:db8::17" {
		t.Fatalf("IPv6 DataEvent fields = ip:%#x family:%d addr:%q", ev.RemoteIP, ev.RemoteFamily, ev.RemoteAddressString())
	}
}
