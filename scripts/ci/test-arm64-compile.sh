#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

TRUE_BIN="${TRUE_BIN:-/usr/bin/true}"
if [[ ! -x "$TRUE_BIN" ]]; then
  TRUE_BIN="$(command -v true)"
fi

echo "[ci] linux/arm64 compile-only test"
GOOS=linux GOARCH=arm64 go test -exec "$TRUE_BIN" \
  ./cmd/nefi-agent \
  ./internal/agent/ebpf \
  ./internal/agent/grpc \
  ./internal/agent/k8s \
  ./internal/server/collector \
  ./internal/server/api
