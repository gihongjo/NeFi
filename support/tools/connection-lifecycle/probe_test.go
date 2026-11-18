package main

import (
	"bytes"
	"encoding/binary"
	"github.com/cilium/ebpf"
	"github.com/cilium/ebpf/asm"
	"testing"
)

func TestCompareCountsRejectsMissingExtraAndMismatched(t *testing.T) {
	want := map[uint64]counts{0: {}, 123: {Send: 1}}
	for name, actual := range map[string]map[uint64]counts{
		"missing-zero": {123: {Send: 1}},
		"extra":        {0: {}, 123: {Send: 1}, 456: {Recv: 1}},
		"wrong-cookie": {0: {}, 456: {Send: 1}},
		"wrong-count":  {0: {}, 123: {Recv: 1}},
		"zero-cookie":  {0: {Send: 1}, 123: {Send: 1}},
	} {
		t.Run(name, func(t *testing.T) {
			if err := compareCounts(actual, want); err == nil {
				t.Fatalf("accepted invalid evidence: %v", actual)
			}
		})
	}
	if err := compareCounts(want, want); err != nil {
		t.Fatal(err)
	}
}

func TestCookieProgramScopeAndEncoding(t *testing.T) {
	for direction, target := range []string{"tcp_sendmsg", "tcp_recvmsg"} {
		p := cookieProgram(target, direction, scope{Device: 4, Inode: 1234, TGID: 42}, 99)
		if p.Type != ebpf.Tracing || p.AttachType != ebpf.AttachTraceFEntry || p.AttachTo != target {
			t.Fatalf("unexpected hook: %+v", p)
		}
		var buffer bytes.Buffer
		if err := p.Instructions.Marshal(&buffer, binary.LittleEndian); err != nil {
			t.Fatal(err)
		}
		calls := make(map[asm.BuiltinFunc]int)
		for _, ins := range p.Instructions {
			if ins.IsBuiltinCall() {
				calls[asm.BuiltinFunc(ins.Constant)]++
			}
		}
		if calls[asm.FnGetNsCurrentPidTgid] != 1 || calls[asm.FnGetSocketCookie] != 1 {
			t.Fatalf("namespace-scoped cookie helpers missing: %v", calls)
		}
		for helper := range calls {
			switch helper {
			case asm.FnGetNsCurrentPidTgid, asm.FnGetSocketCookie, asm.FnMapLookupElem, asm.FnMapUpdateElem:
			default:
				t.Fatalf("unexpected helper %s", helper)
			}
		}
		if p.Instructions[9].Constant != 42 || p.Instructions[9].Reference() != "exit" {
			t.Fatal("TGID filter must precede socket lookup")
		}
	}
}
