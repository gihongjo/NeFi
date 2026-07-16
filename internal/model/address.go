package model

import (
	"net/netip"
	"strings"
)

// IPv4Address converts the legacy host-order uint32 representation to its
// canonical dotted-decimal form. Zero remains the unknown-address sentinel.
func IPv4Address(ip uint32) string {
	if ip == 0 {
		return ""
	}
	return netip.AddrFrom4([4]byte{
		byte(ip >> 24),
		byte(ip >> 16),
		byte(ip >> 8),
		byte(ip),
	}).String()
}

// CanonicalRemoteAddress prefers a validated dual-stack address and falls
// back to the legacy IPv4 field. Zones and unspecified addresses are not
// stable topology identifiers, so they are rejected.
func CanonicalRemoteAddress(remoteAddr string, remoteIP uint32) string {
	if raw := strings.TrimSpace(remoteAddr); raw != "" {
		if addr, err := netip.ParseAddr(raw); err == nil && addr.Zone() == "" && !addr.IsUnspecified() {
			return addr.Unmap().String()
		}
	}
	return IPv4Address(remoteIP)
}
