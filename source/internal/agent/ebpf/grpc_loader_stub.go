//go:build !linux

package ebpf

import (
	"fmt"
	"time"

	ciliumebpf "github.com/cilium/ebpf"
)

// GRPCLoader is a no-op stub on non-Linux platforms.
type GRPCLoader struct{}

// NewGRPCLoader always returns an error on non-Linux platforms.
func NewGRPCLoader(_, _, _ *ciliumebpf.Map) (*GRPCLoader, error) {
	return nil, fmt.Errorf("gRPC tracing requires Linux")
}

// Close is a no-op.
func (g *GRPCLoader) Close() {}

// AttachStats returns zero stats on non-Linux platforms.
func (g *GRPCLoader) AttachStats() GRPCAttachStats { return GRPCAttachStats{} }

// GRPCScanner is a no-op stub on non-Linux platforms.
type GRPCScanner struct{}

// NewGRPCScanner returns a no-op scanner.
func NewGRPCScanner(_ *GRPCLoader, _ time.Duration, _ PIDFilter) *GRPCScanner {
	return &GRPCScanner{}
}

func NewGRPCScannerWithTargetResolver(_ *GRPCLoader, _ time.Duration, _ PIDFilter, _ func(pid uint32) string) *GRPCScanner {
	return &GRPCScanner{}
}

// Start is a no-op.
func (s *GRPCScanner) Start() {}

// Stop is a no-op.
func (s *GRPCScanner) Stop() {}
