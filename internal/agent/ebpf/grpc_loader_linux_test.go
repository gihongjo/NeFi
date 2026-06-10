//go:build linux

package ebpf

import (
	"testing"
	"time"
)

func TestGRPCLoaderCleanupMissingProcRootAttachment(t *testing.T) {
	loader := &GRPCLoader{
		attachments: newAttachTracker(10*time.Second, time.Minute),
	}
	path := "/proc/999999999/root/bin/grpcbin"
	loader.attachments.markAttached(path, time.Now())

	if removed := loader.cleanupMissingAttachments(); removed != 1 {
		t.Fatalf("removed = %d, want 1", removed)
	}
	if loader.attachments.isAttached(path) {
		t.Fatalf("missing proc-root path should be removed from attached set")
	}
}

func TestGRPCLoaderCleanupKeepsNonProcAttachment(t *testing.T) {
	loader := &GRPCLoader{
		attachments: newAttachTracker(10*time.Second, time.Minute),
	}
	path := "/tmp/nefi-missing-grpcbin"
	loader.attachments.markAttached(path, time.Now())

	if removed := loader.cleanupMissingAttachments(); removed != 0 {
		t.Fatalf("removed = %d, want 0", removed)
	}
	if !loader.attachments.isAttached(path) {
		t.Fatalf("non-proc path should remain attached")
	}
}
