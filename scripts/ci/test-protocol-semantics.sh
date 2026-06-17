#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/nefi-protocol-semantics.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"
export GOTMPDIR="${GOTMPDIR:-$tmp_dir/gotmp}"
export GOCACHE="${GOCACHE:-$tmp_dir/gocache}"
GO_TEST_PARALLELISM="${GO_TEST_PARALLELISM:-2}"

echo "[ci] protocol registry drift"
scripts/ci/test-protocol-registry-drift.sh

require_text() {
  local file="$1"
  local needle="$2"
  if ! grep -Fq "$needle" "$file"; then
    echo "[ci] ${file} missing expected text: ${needle}" >&2
    exit 1
  fi
}

echo "[ci] BPF scatter-gather protocol capture guard"
require_text bpf/nefi_trace.c "MAX_IOVEC_COPY"
require_text bpf/nefi_trace.c "copy_iovecs_probe"
require_text bpf/nefi_trace.c "emit_event_linear"
require_text bpf/nefi_trace.c "emit_event_iov"
require_text bpf/nefi_trace.c "a.iovcnt = (u32)iovcnt"
require_text bpf/nefi_trace.c "a.iovcnt = (u32)ctx->args[2]"
require_text bpf/nefi_trace.c "event->msg_size = probe_len"
require_text bpf/nefi_trace.c "event->msg[i] = probe[i]"

echo "[ci] protocol semantic Go regression tests"
go test -p="$GO_TEST_PARALLELISM" \
  ./internal/model \
  ./internal/agent/grpc \
  ./internal/server/aggregator \
  ./internal/server/api \
  ./internal/server/hub \
  ./internal/semantic/...

echo "[ci] host-safe semantic tests complete; run make ci-linux-agent for Linux agent semantic enricher tests"
echo "[ci] protocol semantics PASS"
