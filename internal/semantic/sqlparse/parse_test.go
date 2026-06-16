package sqlparse

import (
	"strings"
	"testing"
)

func TestSummarizeFingerprintsWithoutRawSQL(t *testing.T) {
	got := Summarize([]byte("select * from accounts where tenant_id = 'secret-tenant' and id = 123"), false)
	if got == nil {
		t.Fatal("Summarize() = nil")
	}
	if got.Operation != "SELECT" {
		t.Fatalf("Operation = %q, want SELECT", got.Operation)
	}
	if !strings.HasPrefix(got.Resource, "query:") || len(got.Fingerprint) != fingerprintHexLength {
		t.Fatalf("fingerprint/resource = %q/%q", got.Fingerprint, got.Resource)
	}
	for _, forbidden := range []string{"accounts", "tenant", "secret", "123"} {
		if strings.Contains(got.Resource, forbidden) || strings.Contains(got.Fingerprint, forbidden) {
			t.Fatalf("summary leaked %q: %+v", forbidden, got)
		}
	}
}

func TestSummarizeNormalizesLiterals(t *testing.T) {
	a := Summarize([]byte("SELECT * FROM items WHERE id = 1 AND name = 'alpha'"), false)
	b := Summarize([]byte("select * from items where id = 999 and name = 'beta'"), false)
	if a == nil || b == nil {
		t.Fatalf("Summarize() returned nil: %+v %+v", a, b)
	}
	if a.Fingerprint != b.Fingerprint {
		t.Fatalf("fingerprints differ for literal-only changes: %q vs %q", a.Fingerprint, b.Fingerprint)
	}
}

func TestSummarizeDifferentOperations(t *testing.T) {
	got := Summarize([]byte("/* warmup */\nUPDATE items SET value = 1 WHERE id = 2"), false)
	if got == nil {
		t.Fatal("Summarize() = nil")
	}
	if got.Operation != "UPDATE" {
		t.Fatalf("Operation = %q, want UPDATE", got.Operation)
	}
}

func TestSummarizeTruncated(t *testing.T) {
	got := Summarize([]byte("INSERT INTO events VALUES (1)"), true)
	if got == nil {
		t.Fatal("Summarize() = nil")
	}
	if !got.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}
