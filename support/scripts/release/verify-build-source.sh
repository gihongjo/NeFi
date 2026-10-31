#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

source support/scripts/release/status-lib.sh

IMAGE="${1:-${IMAGE:-}}"

fail() {
  echo "[release-build-source] $*" >&2
  exit 1
}

[[ -n "$IMAGE" ]] || fail "image is required"

image_source_sha="$(release_image_source_sha "$IMAGE")"
if [[ -z "$image_source_sha" ]]; then
  exit 0
fi

current_commit="$(git rev-parse HEAD)"
image_source_commit="$(release_git_commit_for_sha "$image_source_sha")"
[[ -n "$image_source_commit" ]] || fail "image source sha does not resolve to a git commit: ${image_source_sha}"

if [[ "$current_commit" != "$image_source_commit" ]]; then
  fail "image tag source sha ${image_source_sha} does not match current checkout $(git rev-parse --short=7 HEAD); build from ${image_source_sha} or use an image tag for the current checkout"
fi
