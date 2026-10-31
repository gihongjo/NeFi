//go:build !linux

package ebpf

// ProcessInfoForPID is Linux-only.
func ProcessInfoForPID(_ uint32) (exePath, comm string, ok bool) {
	return "", "", false
}

// CgroupIDForPID is Linux-only.
func CgroupIDForPID(_ uint32) (uint64, bool) {
	return 0, false
}
