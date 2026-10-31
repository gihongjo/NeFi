#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/nefi-go-test.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"
export GOTMPDIR="${GOTMPDIR:-$tmp_dir/gotmp}"
export GOCACHE="${GOCACHE:-$tmp_dir/gocache}"
GO_TEST_PARALLELISM="${GO_TEST_PARALLELISM:-2}"

echo "[ci] go test ./source/... (-p=${GO_TEST_PARALLELISM})"
go test -p="$GO_TEST_PARALLELISM" ./source/...
