package ebpf

import (
	"errors"
	"os"
	"sort"
	"strings"
	"time"
)

const (
	defaultAttachBaseBackoff = 30 * time.Second
	defaultAttachMaxBackoff  = 10 * time.Minute
	attachStatusLogInterval  = time.Minute
)

type attachReason string

const (
	attachReasonNotTarget          attachReason = "not_target"
	attachReasonSymbolNotFound     attachReason = "symbol_not_found"
	attachReasonStrippedBinary     attachReason = "stripped_binary"
	attachReasonUnsupportedRuntime attachReason = "unsupported_runtime"
	attachReasonPermissionDenied   attachReason = "permission_denied"
	attachReasonAttachFailed       attachReason = "attach_failed"
	attachReasonAlreadyAttached    attachReason = "already_attached"
	attachReasonFileMissing        attachReason = "file_missing"
	attachReasonInvalidELF         attachReason = "invalid_elf"
)

var errAlreadyAttached = errors.New("already attached")

type attachRecord struct {
	Path        string
	Target      string
	Reason      attachReason
	Err         string
	Attempts    int
	LastAttempt time.Time
	NextRetry   time.Time
}

type attachSummary struct {
	Attached         int
	Failed           int
	RetryPending     int
	FailureReasons   map[attachReason]int
	Targets          []attachTargetStatus
	TargetsTruncated bool
}

type attachTargetStatus struct {
	Target        string
	Status        string
	Reason        attachReason
	Attempts      int
	NextRetryUnix int64
}

type attachTracker struct {
	attached    map[string]attachRecord
	failed      map[string]attachRecord
	baseBackoff time.Duration
	maxBackoff  time.Duration
}

func newAttachTracker(baseBackoff, maxBackoff time.Duration) *attachTracker {
	if baseBackoff <= 0 {
		baseBackoff = defaultAttachBaseBackoff
	}
	if maxBackoff < baseBackoff {
		maxBackoff = baseBackoff
	}
	return &attachTracker{
		attached:    make(map[string]attachRecord),
		failed:      make(map[string]attachRecord),
		baseBackoff: baseBackoff,
		maxBackoff:  maxBackoff,
	}
}

func (t *attachTracker) isAttached(path string) bool {
	if t == nil {
		return false
	}
	_, ok := t.attached[path]
	return ok
}

func (t *attachTracker) shouldAttempt(path string, now time.Time) bool {
	if t == nil || path == "" {
		return false
	}
	if _, ok := t.attached[path]; ok {
		return false
	}
	rec, ok := t.failed[path]
	if !ok {
		return true
	}
	return !now.Before(rec.NextRetry)
}

func (t *attachTracker) markAttached(path string, now time.Time) attachRecord {
	return t.markAttachedTarget(path, "", now)
}

func (t *attachTracker) markAttachedTarget(path, target string, now time.Time) attachRecord {
	rec := attachRecord{
		Path:        path,
		Target:      target,
		LastAttempt: now,
	}
	t.attached[path] = rec
	delete(t.failed, path)
	return rec
}

func (t *attachTracker) removeAttachedWhere(shouldRemove func(path string) bool) []string {
	if t == nil || shouldRemove == nil {
		return nil
	}
	removed := make([]string, 0)
	for path := range t.attached {
		if !shouldRemove(path) {
			continue
		}
		delete(t.attached, path)
		removed = append(removed, path)
	}
	sort.Strings(removed)
	return removed
}

func (t *attachTracker) removeFailedWhere(shouldRemove func(path string) bool) []string {
	if t == nil || shouldRemove == nil {
		return nil
	}
	removed := make([]string, 0)
	for path := range t.failed {
		if !shouldRemove(path) {
			continue
		}
		delete(t.failed, path)
		removed = append(removed, path)
	}
	sort.Strings(removed)
	return removed
}

func (t *attachTracker) markFailed(path string, reason attachReason, err error, now time.Time) attachRecord {
	return t.markFailedTarget(path, "", reason, err, now)
}

func (t *attachTracker) markFailedTarget(path, target string, reason attachReason, err error, now time.Time) attachRecord {
	if reason == "" {
		reason = attachReasonAttachFailed
	}
	attempts := 1
	if prev, ok := t.failed[path]; ok {
		attempts = prev.Attempts + 1
		if target == "" {
			target = prev.Target
		}
	}
	delay := t.nextDelay(attempts)
	rec := attachRecord{
		Path:        path,
		Target:      target,
		Reason:      reason,
		Err:         errString(err),
		Attempts:    attempts,
		LastAttempt: now,
		NextRetry:   now.Add(delay),
	}
	t.failed[path] = rec
	return rec
}

func (t *attachTracker) summary(now time.Time) attachSummary {
	return t.summaryWithTargetLimit(now, 0)
}

func (t *attachTracker) summaryWithTargetLimit(now time.Time, targetLimit int) attachSummary {
	if t == nil {
		return attachSummary{}
	}
	s := attachSummary{
		Attached:       len(t.attached),
		Failed:         len(t.failed),
		FailureReasons: make(map[attachReason]int),
	}
	statuses := make([]attachTargetStatus, 0, len(t.attached)+len(t.failed))
	for _, rec := range t.attached {
		statuses = append(statuses, attachTargetStatus{
			Target: rec.targetOrUnknown(),
			Status: "attached",
		})
	}
	for _, rec := range t.failed {
		s.FailureReasons[rec.Reason]++
		status := "failed"
		if now.Before(rec.NextRetry) {
			s.RetryPending++
			status = "retry_pending"
		}
		statuses = append(statuses, attachTargetStatus{
			Target:        rec.targetOrUnknown(),
			Status:        status,
			Reason:        rec.Reason,
			Attempts:      rec.Attempts,
			NextRetryUnix: unixOrZero(rec.NextRetry),
		})
	}
	sort.Slice(statuses, func(i, j int) bool {
		if statusRank(statuses[i].Status) != statusRank(statuses[j].Status) {
			return statusRank(statuses[i].Status) < statusRank(statuses[j].Status)
		}
		if statuses[i].Target != statuses[j].Target {
			return statuses[i].Target < statuses[j].Target
		}
		if statuses[i].Status != statuses[j].Status {
			return statuses[i].Status < statuses[j].Status
		}
		return statuses[i].Reason < statuses[j].Reason
	})
	if targetLimit > 0 && len(statuses) > targetLimit {
		s.Targets = statuses[:targetLimit]
		s.TargetsTruncated = true
	} else {
		s.Targets = statuses
	}
	return s
}

func statusRank(status string) int {
	switch status {
	case "retry_pending":
		return 0
	case "failed":
		return 1
	case "attached":
		return 2
	default:
		return 3
	}
}

func (r attachRecord) targetOrUnknown() string {
	if r.Target != "" {
		return r.Target
	}
	return "unknown"
}

func unixOrZero(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.Unix()
}

func (t *attachTracker) nextDelay(attempts int) time.Duration {
	if attempts <= 1 {
		return t.baseBackoff
	}

	delay := t.baseBackoff
	for i := 1; i < attempts; i++ {
		if delay >= t.maxBackoff || delay > t.maxBackoff/2 {
			return t.maxBackoff
		}
		delay *= 2
	}
	if delay > t.maxBackoff {
		return t.maxBackoff
	}
	return delay
}

func classifySymbolError(err error) attachReason {
	if err == nil {
		return attachReasonAttachFailed
	}
	if errors.Is(err, errAlreadyAttached) {
		return attachReasonAlreadyAttached
	}
	if errors.Is(err, os.ErrPermission) {
		return attachReasonPermissionDenied
	}
	if errors.Is(err, os.ErrNotExist) {
		return attachReasonFileMissing
	}

	msg := strings.ToLower(err.Error())
	switch {
	case strings.Contains(msg, "permission denied") || strings.Contains(msg, "operation not permitted"):
		return attachReasonPermissionDenied
	case strings.Contains(msg, "no such file") || strings.Contains(msg, "deleted"):
		return attachReasonFileMissing
	case strings.Contains(msg, "no symbol table"):
		return attachReasonStrippedBinary
	case strings.Contains(msg, "unsupported architecture") || strings.Contains(msg, "unsupported runtime"):
		return attachReasonUnsupportedRuntime
	case strings.Contains(msg, "bad magic") || strings.Contains(msg, "not elf") || strings.Contains(msg, "invalid elf"):
		return attachReasonInvalidELF
	case strings.Contains(msg, "symbols not found") || strings.Contains(msg, "symbol not found") || strings.Contains(msg, " symbol"):
		return attachReasonSymbolNotFound
	default:
		return attachReasonAttachFailed
	}
}

func classifyAttachError(err error) attachReason {
	if err == nil {
		return attachReasonAttachFailed
	}
	if errors.Is(err, errAlreadyAttached) {
		return attachReasonAlreadyAttached
	}
	if errors.Is(err, os.ErrPermission) {
		return attachReasonPermissionDenied
	}
	if errors.Is(err, os.ErrNotExist) {
		return attachReasonFileMissing
	}

	msg := strings.ToLower(err.Error())
	switch {
	case strings.Contains(msg, "permission denied") || strings.Contains(msg, "operation not permitted"):
		return attachReasonPermissionDenied
	case strings.Contains(msg, "no such file") || strings.Contains(msg, "deleted"):
		return attachReasonFileMissing
	default:
		return attachReasonAttachFailed
	}
}

func shouldLogAttachFailure(rec attachRecord) bool {
	switch rec.Reason {
	case attachReasonNotTarget,
		attachReasonSymbolNotFound,
		attachReasonStrippedBinary,
		attachReasonUnsupportedRuntime,
		attachReasonInvalidELF:
		return false
	}
	return rec.Attempts == 1 || rec.Attempts%5 == 0
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
