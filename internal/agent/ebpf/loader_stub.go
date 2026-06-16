//go:build !linux

package ebpf

import (
	"errors"

	ciliumebpf "github.com/cilium/ebpf"
	"github.com/gihongjo/nefi/internal/model"
)

// Loader는 Linux 전용이다. 비-Linux 환경에서는 사용 불가.
type Loader struct{}

// New는 비-Linux 환경에서 항상 에러를 반환한다.
func New() (*Loader, error) {
	return nil, errors.New("eBPF loader is Linux-only")
}

func (l *Loader) Read() (*model.DataEvent, error) {
	return nil, errors.New("eBPF loader is Linux-only")
}

func (l *Loader) EventsMap() *ciliumebpf.Map { return nil }

func (l *Loader) EventStatsMap() *ciliumebpf.Map { return nil }

func (l *Loader) AllowedPidsMap() *ciliumebpf.Map { return nil }

func (l *Loader) AllowedCgroupsMap() *ciliumebpf.Map { return nil }

func (l *Loader) BPFStats() (BPFStatsSnapshot, error) { return BPFStatsSnapshot{}, nil }

func (l *Loader) ReplaceAllowedPIDs(_ []uint32) error {
	return errors.New("eBPF loader is Linux-only")
}

func (l *Loader) ReplaceAllowedCgroups(_ []uint64) error {
	return errors.New("eBPF loader is Linux-only")
}

func (l *Loader) ReplaceEnabledProtocols(_ []model.Protocol) error {
	return errors.New("eBPF loader is Linux-only")
}

func (l *Loader) Close() {}
