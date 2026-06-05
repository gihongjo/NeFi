//go:build linux

package ebpf

import "os"

func resolveProcRootPath(pid, path string) string {
	if path == "" || path[0] != '/' {
		return path
	}
	if _, err := os.Stat(path); err == nil {
		return path
	}
	return "/proc/" + pid + "/root" + path
}
