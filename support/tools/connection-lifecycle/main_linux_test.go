//go:build linux

package main

import (
	"testing"

	"golang.org/x/sys/unix"
)

func TestInvalidModeDoesNotLoad(t *testing.T) {
	r := &result{}
	if err := run("invalid", r); err == nil || len(r.Loaded) != 0 || len(r.Attached) != 0 {
		t.Fatalf("invalid mode must fail before BPF access: %+v, %v", r, err)
	}
}

// These tests need no BPF privileges and do not prove tracing capability.
func TestLoopbackFixtureAndFDAlias(t *testing.T) {
	p, err := newPair()
	if err != nil {
		t.Fatal(err)
	}
	defer p.close()
	if err := exchange(p.client, p.server); err != nil {
		t.Fatal(err)
	}
	if err := exchange(p.server, p.client); err != nil {
		t.Fatal(err)
	}
	c, err := socketCookie(p.client)
	if err != nil {
		t.Fatal(err)
	}
	alias, err := unix.FcntlInt(uintptr(p.client), unix.F_DUPFD_CLOEXEC, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(alias)
	aliasCookie, err := socketCookie(alias)
	if err != nil || aliasCookie != c {
		t.Fatalf("alias cookie = %d, want %d: %v", aliasCookie, c, err)
	}
	p.close()
	p.close() // Closing the fixture twice must not close unrelated future FDs.
	if stillLive, err := socketCookie(alias); err != nil || stillLive != c {
		t.Fatalf("alias lost after original FD close: %d, %v", stillLive, err)
	}
}
