#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

EBPF_GENERATE_IMAGE="${EBPF_GENERATE_IMAGE:-nefi-ebpf-generate:local}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"

echo "[ci] building Linux eBPF/Go toolchain image: ${EBPF_GENERATE_IMAGE}"
docker build --target agent-build-base -f support/Dockerfile.agent -t "$EBPF_GENERATE_IMAGE" .

echo "[ci] regenerating eBPF artifacts with host-backed Go temp/cache"
docker run --rm \
  -e HOST_UID="$(id -u)" \
  -e HOST_GID="$(id -g)" \
  -e GOTMPDIR=/ci-cache/gotmp \
  -e GOCACHE=/ci-cache/gocache \
  -v "$ROOT_DIR:/app" \
  -v "$tmp_dir:/ci-cache" \
  -w /app/source/internal/agent/ebpf \
  "$EBPF_GENERATE_IMAGE" \
  sh -c 'go generate && chown "$HOST_UID:$HOST_GID" *trace_*_bpfel.go *trace_*_bpfel.o'
