//go:build linux

package ebpf

import (
	"encoding/binary"
	"testing"
)

func TestSSLConnInfoMapMatchesMainTraceObject(t *testing.T) {
	mainSpec, err := loadNefiTrace()
	if err != nil {
		t.Fatalf("load main trace spec: %v", err)
	}
	sslSpec, err := loadSslTrace()
	if err != nil {
		t.Fatalf("load SSL trace spec: %v", err)
	}

	mainMap := mainSpec.Maps["conn_info"]
	sslMap := sslSpec.Maps["conn_info"]
	if mainMap == nil || sslMap == nil {
		t.Fatalf("conn_info specs: main=%v ssl=%v", mainMap != nil, sslMap != nil)
	}
	if mainMap.Type != sslMap.Type ||
		mainMap.KeySize != sslMap.KeySize ||
		mainMap.ValueSize != sslMap.ValueSize ||
		mainMap.MaxEntries != sslMap.MaxEntries ||
		mainMap.Flags != sslMap.Flags {
		t.Fatalf("conn_info map mismatch: main=%+v ssl=%+v", mainMap, sslMap)
	}
	if got := uint32(binary.Size(connInfoT{})); mainMap.ValueSize != got || got != 24 {
		t.Fatalf("conn_info value size = BPF:%d Go:%d, want 24", mainMap.ValueSize, got)
	}
}
