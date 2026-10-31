#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

PYTHONPYCACHEPREFIX="$tmp_dir/pycache" python3 -m py_compile \
  support/scripts/protocol-gate-check.py \
  support/scripts/ci/test-protocol-gate-check.py

echo "[ci] protocol gate checker unit tests"
PYTHONDONTWRITEBYTECODE=1 python3 support/scripts/ci/test-protocol-gate-check.py
PYTHONDONTWRITEBYTECODE=1 python3 support/scripts/ci/test-observation-contract.py
