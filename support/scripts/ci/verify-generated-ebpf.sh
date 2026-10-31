#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

GENERATED=(
  source/internal/agent/ebpf/grpctrace_arm64_bpfel.go
  source/internal/agent/ebpf/grpctrace_arm64_bpfel.o
  source/internal/agent/ebpf/grpctrace_x86_bpfel.go
  source/internal/agent/ebpf/grpctrace_x86_bpfel.o
  source/internal/agent/ebpf/nefitrace_arm64_bpfel.go
  source/internal/agent/ebpf/nefitrace_arm64_bpfel.o
  source/internal/agent/ebpf/nefitrace_x86_bpfel.go
  source/internal/agent/ebpf/nefitrace_x86_bpfel.o
  source/internal/agent/ebpf/ssltrace_arm64_bpfel.go
  source/internal/agent/ebpf/ssltrace_arm64_bpfel.o
  source/internal/agent/ebpf/ssltrace_x86_bpfel.go
  source/internal/agent/ebpf/ssltrace_x86_bpfel.o
)

echo "[ci] regenerating eBPF artifacts"
make generate-ebpf

echo "[ci] checking committed eBPF artifacts"
if ! git diff --exit-code -- "${GENERATED[@]}"; then
  echo
  echo "[ci] generated eBPF artifacts are stale. Run 'make generate-ebpf' and commit the updated files." >&2
  exit 1
fi
