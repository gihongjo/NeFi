//go:build !linux

package ebpf

// SeedExistingSockets는 Linux 전용이다. 비-Linux 환경에서는 아무것도 하지 않는다.
func (l *Loader) SeedExistingSockets(_ PIDFilter) int { return 0 }

// FDRemoteIP는 Linux 전용이다. 비-Linux 환경에서는 항상 0을 반환한다.
func FDRemoteIP(pid, fd uint32) uint32 { return 0 }
