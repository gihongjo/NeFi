//go:build !linux

package ebpf

// SeedExistingSockets는 Linux 전용이다. 비-Linux 환경에서는 아무것도 하지 않는다.
func (l *Loader) SeedExistingSockets(_ PIDFilter) int { return 0 }

// RemoteEndpoint mirrors the Linux scanner result on unsupported platforms.
type RemoteEndpoint struct {
	RemoteIP     uint32
	RemotePort   uint16
	RemoteFamily uint8
	RemoteAddr   [16]byte
}

func (e RemoteEndpoint) AddressString() string { return "" }

func FDRemoteEndpoint(pid, fd uint32) (RemoteEndpoint, bool) {
	return RemoteEndpoint{}, false
}

// FDRemoteIP는 Linux 전용이다. 비-Linux 환경에서는 항상 0을 반환한다.
func FDRemoteIP(pid, fd uint32) uint32 { return 0 }
