//go:build linux

package ebpf

import (
	"os"
	"strconv"
	"strings"
)

func parseProcPID(pid string) (uint32, bool) {
	pid64, err := strconv.ParseUint(pid, 10, 32)
	if err != nil {
		return 0, false
	}
	return uint32(pid64), true
}

func readProcComm(pid string) string {
	data, err := os.ReadFile("/proc/" + pid + "/comm")
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}

// ProcessInfoForPID returns executable path and comm for a host PID.
func ProcessInfoForPID(pid uint32) (exePath, comm string, ok bool) {
	pidStr := strconv.FormatUint(uint64(pid), 10)
	exePath, err := os.Readlink("/proc/" + pidStr + "/exe")
	if err != nil {
		return "", readProcComm(pidStr), false
	}
	return exePath, readProcComm(pidStr), true
}
