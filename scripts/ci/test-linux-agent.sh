#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

EBPF_GENERATE_IMAGE="${EBPF_GENERATE_IMAGE:-nefi-ebpf-generate:local}"

echo "[ci] building Linux eBPF/Go toolchain image: ${EBPF_GENERATE_IMAGE}"
docker build --target agent-build-base -f Dockerfile.agent -t "$EBPF_GENERATE_IMAGE" .

echo "[ci] linux/amd64 agent and server package tests"
docker run --rm \
  -v "$ROOT_DIR:/app" \
  -w /app \
  "$EBPF_GENERATE_IMAGE" \
  go test \
    ./cmd/nefi-agent \
    ./internal/agent/ebpf \
    ./internal/agent/grpc \
    ./internal/agent/k8s \
    ./internal/server/collector \
    ./internal/server/api
