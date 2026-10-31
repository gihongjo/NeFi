//go:build !linux

package ebpf

import (
	"fmt"
	"time"

	ciliumebpf "github.com/cilium/ebpf"
)

// SSLLoader is a no-op stub on non-Linux platforms.
type SSLLoader struct{}

// NewSSLLoader always returns an error on non-Linux platforms.
func NewSSLLoader(_, _, _ *ciliumebpf.Map) (*SSLLoader, error) {
	return nil, fmt.Errorf("SSL tracing requires Linux")
}

// Close is a no-op.
func (s *SSLLoader) Close() {}

// ReplaceAllowedPIDs is a no-op on non-Linux platforms.
func (s *SSLLoader) ReplaceAllowedPIDs(_ []uint32) error { return nil }

// ReplaceAllowedCgroups is a no-op on non-Linux platforms.
func (s *SSLLoader) ReplaceAllowedCgroups(_ []uint64) error { return nil }

// ProcScanner is a no-op stub on non-Linux platforms.
type ProcScanner struct{}

// NewProcScanner returns a no-op scanner.
func NewProcScanner(_ *SSLLoader, _ time.Duration, _ PIDFilter, _, _ bool) *ProcScanner {
	return &ProcScanner{}
}

// Start is a no-op.
func (p *ProcScanner) Start() {}

// Stop is a no-op.
func (p *ProcScanner) Stop() {}
