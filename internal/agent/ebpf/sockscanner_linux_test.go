//go:build linux

package ebpf

import (
	"strings"
	"testing"
)

func TestParseTCPConnFieldsIPv4(t *testing.T) {
	fields := strings.Fields("0: 14C1640A:9F4A 6B57FE0A:2328 01 00000000:00000000 02:000002A1 00000000 65532 0 246872822 2 ffff89109f6e1a40 20 4 28 10 -1")

	inode, ci, ok := parseTCPConnFields(fields, false)
	if !ok {
		t.Fatalf("expected IPv4 tcp line to parse")
	}
	if inode != 246872822 {
		t.Fatalf("inode = %d, want 246872822", inode)
	}
	if ci.LocalPort != 40778 || ci.RemotePort != 9000 {
		t.Fatalf("ports = local:%d remote:%d, want local:40778 remote:9000", ci.LocalPort, ci.RemotePort)
	}
	if ci.RemoteIP != 0x0afe576b {
		t.Fatalf("remote ip = %#x, want 0x0afe576b", ci.RemoteIP)
	}
	if ci.RemoteFamily != 2 || ci.RemoteAddressString() != "10.254.87.107" {
		t.Fatalf("remote address = family:%d addr:%q", ci.RemoteFamily, ci.RemoteAddressString())
	}
}

func TestParseTCPConnFieldsIPv4MappedTCP6(t *testing.T) {
	fields := strings.Fields("2: 0000000000000000FFFF000011C1640A:2328 0000000000000000FFFF000014C1640A:9F4A 01 00000000:00000000 02:000002A8 00000000 0 0 246874473 2 ffff89111796a600 22 4 29 10 -1")

	inode, ci, ok := parseTCPConnFields(fields, true)
	if !ok {
		t.Fatalf("expected IPv4-mapped tcp6 line to parse")
	}
	if inode != 246874473 {
		t.Fatalf("inode = %d, want 246874473", inode)
	}
	if ci.LocalPort != 9000 || ci.RemotePort != 40778 {
		t.Fatalf("ports = local:%d remote:%d, want local:9000 remote:40778", ci.LocalPort, ci.RemotePort)
	}
	if ci.RemoteIP != 0x0a64c114 {
		t.Fatalf("remote ip = %#x, want 0x0a64c114", ci.RemoteIP)
	}
	if ci.RemoteFamily != 2 || ci.RemoteAddressString() != "10.100.193.20" {
		t.Fatalf("mapped remote address = family:%d addr:%q", ci.RemoteFamily, ci.RemoteAddressString())
	}
}

func TestParseTCPConnFieldsNativeIPv6(t *testing.T) {
	fields := strings.Fields("0: 00000000000000000000000001000000:1F90 B80D0120000000000000000017000000:9F4A 01 00000000:00000000 00:00000000 00000000 0 0 123 1 ffff 0 0 0 0 0")

	inode, ci, ok := parseTCPConnFields(fields, true)
	if !ok {
		t.Fatalf("expected native IPv6 tcp6 line to parse")
	}
	if inode != 123 || ci.RemoteIP != 0 || ci.RemoteFamily != 10 {
		t.Fatalf("native IPv6 fields = inode:%d ipv4:%#x family:%d", inode, ci.RemoteIP, ci.RemoteFamily)
	}
	if got := ci.RemoteAddressString(); got != "2001:db8::17" {
		t.Fatalf("native IPv6 address = %q, want 2001:db8::17", got)
	}
}
