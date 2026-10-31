#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/nefi-linux-compile.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"
export GOTMPDIR="${GOTMPDIR:-$tmp_dir/gotmp}"
export GOCACHE="${GOCACHE:-$tmp_dir/gocache}"
GO_TEST_PARALLELISM="${GO_TEST_PARALLELISM:-2}"

TRUE_BIN="${TRUE_BIN:-/usr/bin/true}"
if [[ ! -x "$TRUE_BIN" ]]; then
  TRUE_BIN="$(command -v true)"
fi

ARCHES="${ARCHES:-amd64 arm64}"
PACKAGES=(
  ./source/cmd/nefi-agent
  ./source/internal/agent/ebpf
  ./source/internal/agent/grpc
  ./source/internal/agent/k8s
  ./source/internal/server/collector
  ./source/internal/server/api
)

for arch in $ARCHES; do
  case "$arch" in
    amd64|arm64) ;;
    *)
      echo "[ci] unsupported Linux compile arch: $arch" >&2
      exit 2
      ;;
  esac
  echo "[ci] linux/${arch} compile-only test"
  GOOS=linux GOARCH="$arch" go test -p="$GO_TEST_PARALLELISM" -exec "$TRUE_BIN" "${PACKAGES[@]}"
done
