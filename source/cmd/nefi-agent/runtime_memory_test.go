//go:build linux

package main

import (
	"runtime/debug"
	"testing"
)

func TestConfigureGoMemoryLimit(t *testing.T) {
	previous := debug.SetMemoryLimit(-1)
	t.Cleanup(func() { debug.SetMemoryLimit(previous) })

	limit, err := configureGoMemoryLimit("268435456", 70)
	if err != nil {
		t.Fatalf("configureGoMemoryLimit() error = %v", err)
	}
	if limit != 187904780 {
		t.Fatalf("limit = %d, want 187904780", limit)
	}
}

func TestConfigureGoMemoryLimitDisabled(t *testing.T) {
	if got, err := configureGoMemoryLimit("invalid", 0); err != nil || got != 0 {
		t.Fatalf("configureGoMemoryLimit(disabled) = (%d, %v), want (0, nil)", got, err)
	}
}

func TestConfigureGoMemoryLimitRejectsInvalidContainerLimit(t *testing.T) {
	for _, value := range []string{"bad", "0", "-1"} {
		if _, err := configureGoMemoryLimit(value, 70); err == nil {
			t.Fatalf("configureGoMemoryLimit(%q) error = nil, want error", value)
		}
	}
}
