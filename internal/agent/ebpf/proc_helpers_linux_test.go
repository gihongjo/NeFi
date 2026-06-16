//go:build linux

package ebpf

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func TestCgroupIDFromProcCgroupPrefersUnifiedPath(t *testing.T) {
	root := t.TempDir()
	unified := filepath.Join(root, "kubepods.slice", "pod123.slice")
	controller := filepath.Join(root, "cpu", "kubepods", "pod456")
	if err := os.MkdirAll(unified, 0o755); err != nil {
		t.Fatalf("mkdir unified: %v", err)
	}
	if err := os.MkdirAll(controller, 0o755); err != nil {
		t.Fatalf("mkdir controller: %v", err)
	}

	want := inodeOf(t, unified)
	got, ok := cgroupIDFromProcCgroup(strings.NewReader(
		"3:cpu,cpuacct:/kubepods/pod456\n"+
			"0::/kubepods.slice/pod123.slice\n",
	), root)
	if !ok {
		t.Fatalf("cgroup id not found")
	}
	if got != want {
		t.Fatalf("cgroup id = %d, want unified inode %d", got, want)
	}
}

func TestCgroupIDFromProcCgroupFallsBackToControllerPath(t *testing.T) {
	root := t.TempDir()
	controller := filepath.Join(root, "memory", "kubepods", "pod456")
	if err := os.MkdirAll(controller, 0o755); err != nil {
		t.Fatalf("mkdir controller: %v", err)
	}

	want := inodeOf(t, controller)
	got, ok := cgroupIDFromProcCgroup(strings.NewReader(
		"6:memory:/kubepods/pod456\n",
	), root)
	if !ok {
		t.Fatalf("cgroup id not found")
	}
	if got != want {
		t.Fatalf("cgroup id = %d, want controller inode %d", got, want)
	}
}

func TestCgroupRootPrefersEnvironment(t *testing.T) {
	t.Setenv(hostCgroupRootEnv, " /tmp/custom-cgroup-root ")

	if got := cgroupRoot(); got != "/tmp/custom-cgroup-root" {
		t.Fatalf("cgroupRoot() = %q, want env root", got)
	}
}

func inodeOf(t *testing.T, path string) uint64 {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("stat %s: %v", path, err)
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		t.Fatalf("stat sys type = %T, want *syscall.Stat_t", info.Sys())
	}
	return stat.Ino
}
