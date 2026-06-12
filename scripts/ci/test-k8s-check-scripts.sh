#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

require_invalid_output_mode() {
  local name="$1"
  local expected="$2"
  shift 2
  local out="$tmp_dir/${name}.out"

  if "$@" >"$out" 2>&1; then
    echo "[ci] expected ${name} to reject invalid output mode" >&2
    exit 1
  fi
  grep -Fq "$expected" "$out"
}

bash -n \
  scripts/k8s-smoke-test.sh \
  scripts/k8s-overhead-check.sh \
  scripts/k8s-soak-test.sh

echo "[ci] k8s check scripts reject invalid output modes"
require_invalid_output_mode \
  smoke-output \
  "NEFI_SMOKE_OUTPUT must be full or summary" \
  env NEFI_SMOKE_OUTPUT=bad scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  overhead-output \
  "NEFI_OVERHEAD_OUTPUT must be full or summary" \
  env NEFI_OVERHEAD_OUTPUT=bad scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  soak-smoke-output \
  "NEFI_SOAK_SMOKE_OUTPUT must be full or summary" \
  env NEFI_SOAK_SMOKE_OUTPUT=bad scripts/k8s-soak-test.sh

require_invalid_output_mode \
  soak-overhead-output \
  "NEFI_SOAK_OVERHEAD_OUTPUT must be full or summary" \
  env NEFI_SOAK_OVERHEAD_OUTPUT=bad scripts/k8s-soak-test.sh

echo "[ci] k8s check scripts PASS"
