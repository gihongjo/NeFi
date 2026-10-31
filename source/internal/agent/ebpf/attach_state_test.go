package ebpf

import (
	"errors"
	"os"
	"testing"
	"time"
)

func TestAttachTrackerFailedBackoffAndRetry(t *testing.T) {
	now := time.Unix(100, 0)
	tracker := newAttachTracker(10*time.Second, time.Minute)

	if !tracker.shouldAttempt("/bin/app", now) {
		t.Fatalf("first attempt should be allowed")
	}

	rec := tracker.markFailed("/bin/app", attachReasonSymbolNotFound, errors.New("missing symbol"), now)
	if rec.Attempts != 1 {
		t.Fatalf("attempts = %d, want 1", rec.Attempts)
	}
	if got, want := rec.NextRetry.Sub(now), 10*time.Second; got != want {
		t.Fatalf("next retry delay = %s, want %s", got, want)
	}
	if tracker.shouldAttempt("/bin/app", now.Add(9*time.Second)) {
		t.Fatalf("retry should be blocked before next retry")
	}
	if !tracker.shouldAttempt("/bin/app", now.Add(10*time.Second)) {
		t.Fatalf("retry should be allowed at next retry")
	}

	rec = tracker.markFailed("/bin/app", attachReasonSymbolNotFound, errors.New("missing symbol"), now.Add(10*time.Second))
	if rec.Attempts != 2 {
		t.Fatalf("attempts = %d, want 2", rec.Attempts)
	}
	if got, want := rec.NextRetry.Sub(now.Add(10*time.Second)), 20*time.Second; got != want {
		t.Fatalf("second retry delay = %s, want %s", got, want)
	}
}

func TestAttachTrackerMarkAttachedClearsFailure(t *testing.T) {
	now := time.Unix(100, 0)
	tracker := newAttachTracker(10*time.Second, time.Minute)

	tracker.markFailed("/bin/app", attachReasonAttachFailed, errors.New("attach failed"), now)
	tracker.markAttached("/bin/app", now.Add(time.Second))

	if !tracker.isAttached("/bin/app") {
		t.Fatalf("path should be marked attached")
	}
	if tracker.shouldAttempt("/bin/app", now.Add(2*time.Second)) {
		t.Fatalf("attached path should not be retried")
	}
	if _, ok := tracker.failed["/bin/app"]; ok {
		t.Fatalf("failure record should be cleared")
	}
}

func TestAttachTrackerRemoveAttachedWhere(t *testing.T) {
	now := time.Unix(100, 0)
	tracker := newAttachTracker(10*time.Second, time.Minute)
	tracker.markAttached("/proc/100/root/bin/app", now)
	tracker.markAttached("/bin/host-app", now)

	removed := tracker.removeAttachedWhere(func(path string) bool {
		return path == "/proc/100/root/bin/app"
	})

	if len(removed) != 1 || removed[0] != "/proc/100/root/bin/app" {
		t.Fatalf("removed = %v, want proc-root path only", removed)
	}
	if tracker.isAttached("/proc/100/root/bin/app") {
		t.Fatalf("proc-root path should be removed")
	}
	if !tracker.isAttached("/bin/host-app") {
		t.Fatalf("host path should remain attached")
	}
}

func TestAttachTrackerRemoveFailedWhere(t *testing.T) {
	now := time.Unix(100, 0)
	tracker := newAttachTracker(10*time.Second, time.Minute)
	tracker.markFailedTarget("/proc/100/root/bin/app", "jobs/short", attachReasonFileMissing, errors.New("gone"), now)
	tracker.markFailedTarget("/bin/host-app", "default/api", attachReasonAttachFailed, errors.New("failed"), now)

	removed := tracker.removeFailedWhere(func(path string) bool {
		return path == "/proc/100/root/bin/app"
	})

	if len(removed) != 1 || removed[0] != "/proc/100/root/bin/app" {
		t.Fatalf("removed = %v, want proc-root failure only", removed)
	}
	if _, ok := tracker.failed["/proc/100/root/bin/app"]; ok {
		t.Fatalf("proc-root failure should be removed")
	}
	if _, ok := tracker.failed["/bin/host-app"]; !ok {
		t.Fatalf("host failure should remain")
	}
}

func TestAttachTrackerSummary(t *testing.T) {
	now := time.Unix(100, 0)
	tracker := newAttachTracker(10*time.Second, time.Minute)

	tracker.markAttached("/bin/attached", now)
	tracker.markFailed("/bin/failed", attachReasonAttachFailed, errors.New("attach failed"), now)

	summary := tracker.summary(now.Add(5 * time.Second))
	if summary.Attached != 1 || summary.Failed != 1 || summary.RetryPending != 1 {
		t.Fatalf("summary = %+v, want attached=1 failed=1 retry_pending=1", summary)
	}

	summary = tracker.summary(now.Add(10 * time.Second))
	if summary.RetryPending != 0 {
		t.Fatalf("retry pending = %d, want 0", summary.RetryPending)
	}
}

func TestAttachTrackerSummaryIncludesReasonsAndTargets(t *testing.T) {
	now := time.Unix(100, 0)
	tracker := newAttachTracker(10*time.Second, time.Minute)

	tracker.markAttachedTarget("/proc/101/root/app", "nefi-demo/grpcbin", now)
	tracker.markFailedTarget("/proc/102/root/app", "payments/api", attachReasonStrippedBinary, errors.New("no symbol table"), now)
	tracker.markFailedTarget("/proc/103/root/app", "payments/worker", attachReasonSymbolNotFound, errors.New("missing symbol"), now)

	summary := tracker.summaryWithTargetLimit(now.Add(5*time.Second), 2)
	if summary.Attached != 1 || summary.Failed != 2 || summary.RetryPending != 2 {
		t.Fatalf("summary counts = %+v", summary)
	}
	if summary.FailureReasons[attachReasonStrippedBinary] != 1 || summary.FailureReasons[attachReasonSymbolNotFound] != 1 {
		t.Fatalf("failure reasons = %+v", summary.FailureReasons)
	}
	if len(summary.Targets) != 2 || !summary.TargetsTruncated {
		t.Fatalf("targets = %+v truncated=%v, want 2 truncated", summary.Targets, summary.TargetsTruncated)
	}
	for _, target := range summary.Targets {
		if target.Target == "" || target.Target == "unknown" {
			t.Fatalf("target should expose namespace/workload, got %+v", target)
		}
		if target.Status == "attached" {
			t.Fatalf("failed/retry_pending targets should be kept before attached targets under cap: %+v", summary.Targets)
		}
	}
}

func TestClassifyAttachErrors(t *testing.T) {
	tests := []struct {
		name string
		err  error
		want attachReason
	}{
		{
			name: "stripped",
			err:  errors.New("no symbol table in /bin/app"),
			want: attachReasonStrippedBinary,
		},
		{
			name: "symbol",
			err:  errors.New("gRPC transport symbols not found in /bin/app"),
			want: attachReasonSymbolNotFound,
		},
		{
			name: "permission",
			err:  os.ErrPermission,
			want: attachReasonPermissionDenied,
		},
		{
			name: "unsupported",
			err:  errors.New("unsupported architecture: EM_386"),
			want: attachReasonUnsupportedRuntime,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := classifySymbolError(tt.err); got != tt.want {
				t.Fatalf("reason = %s, want %s", got, tt.want)
			}
		})
	}
}

func TestShouldLogAttachFailureSuppressesNonActionableSkips(t *testing.T) {
	reasons := []attachReason{
		attachReasonNotTarget,
		attachReasonSymbolNotFound,
		attachReasonStrippedBinary,
		attachReasonUnsupportedRuntime,
		attachReasonInvalidELF,
	}

	for _, reason := range reasons {
		if shouldLogAttachFailure(attachRecord{Reason: reason, Attempts: 1}) {
			t.Fatalf("reason %s should not be logged by default", reason)
		}
	}
}

func TestShouldLogAttachFailureKeepsActionableFailures(t *testing.T) {
	if !shouldLogAttachFailure(attachRecord{Reason: attachReasonAttachFailed, Attempts: 1}) {
		t.Fatalf("first attach failure should be logged")
	}
	if shouldLogAttachFailure(attachRecord{Reason: attachReasonAttachFailed, Attempts: 2}) {
		t.Fatalf("second attach failure should be suppressed until periodic retry log")
	}
	if !shouldLogAttachFailure(attachRecord{Reason: attachReasonAttachFailed, Attempts: 5}) {
		t.Fatalf("fifth attach failure should be logged")
	}
}
