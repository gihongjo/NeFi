//go:build !linux

package ebpf

// ProcessInfoForPID is Linux-only.
func ProcessInfoForPID(_ uint32) (exePath, comm string, ok bool) {
	return "", "", false
}
