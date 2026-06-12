#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

source scripts/release/status-lib.sh

REGISTRY="${REGISTRY:-ghcr.io/gihongjo}"
TARGETARCH="${TARGETARCH:-amd64}"
KUBECTL="${KUBECTL:-kubectl}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
RELEASE_VERSION="${RELEASE_VERSION:-}"
RELEASE_ALLOW_DIRTY="${RELEASE_ALLOW_DIRTY:-0}"
CHECK_REMOTE_TAGS="${CHECK_REMOTE_TAGS:-1}"
REMOTE_TAG_CHECK_TIMEOUT_SECONDS="${REMOTE_TAG_CHECK_TIMEOUT_SECONDS:-15}"
RUN_CHECKS="${RUN_CHECKS:-1}"
RUN_SLOW_CHECKS="${RUN_SLOW_CHECKS:-0}"
RUN_IMAGE_BUILD="${RUN_IMAGE_BUILD:-0}"

SOURCE_COMMIT="$(git rev-parse HEAD)"
SOURCE_SHORT_SHA="$(git rev-parse --short=7 HEAD)"
STAMP="${STAMP:-$(date -u +%Y%m%d%H%M%S)}"
AGENT_SCOPE="${AGENT_SCOPE:-mvp}"
SERVER_SCOPE="${SERVER_SCOPE:-mvp}"
AGENT_IMAGE="${AGENT_IMAGE:-${REGISTRY}/nefi-agent:${AGENT_SCOPE}-${STAMP}-${SOURCE_SHORT_SHA}}"
SERVER_IMAGE="${SERVER_IMAGE:-${REGISTRY}/nefi-server:${SERVER_SCOPE}-${STAMP}-${SOURCE_SHORT_SHA}}"

fail() {
  echo "[release-preflight] $*" >&2
  exit 1
}

run() {
  echo "[release-preflight] $*"
  "$@"
}

require_bool() {
  local name="$1"
  local value="$2"
  case "$value" in
    0|1) ;;
    *) fail "${name} must be 0 or 1, got: ${value}" ;;
  esac
}

require_clean_worktree() {
  if [[ "$RELEASE_ALLOW_DIRTY" == "1" ]]; then
    echo "[release-preflight] skipping clean worktree check because RELEASE_ALLOW_DIRTY=1"
    return 0
  fi
  if ! git diff --quiet || ! git diff --cached --quiet || [[ -n "$(git status --short)" ]]; then
    fail "working tree must be clean for release preflight; commit or stash changes first"
  fi
}

require_image() {
  local image="$1"
  local component="$2"
  [[ -n "$image" ]] || fail "${component} image is required"
  [[ "$image" == *"/${component}:"* || "$image" == "${component}:"* ]] || \
    fail "${component} image must include /${component}:tag: ${image}"
  [[ "$image" == *":"* ]] || fail "${component} image must include an explicit tag: ${image}"
  [[ "$image" != *":latest" ]] || fail "${component} image must not use latest: ${image}"
  [[ "$image" != *@* ]] || fail "${component} image must be tag-based, not digest-based: ${image}"
}

require_release_image_source() {
  local agent_source_sha
  local server_source_sha
  local image_source_commit
  local non_release_changes

  agent_source_sha="$(release_image_source_sha "$AGENT_IMAGE")"
  server_source_sha="$(release_image_source_sha "$SERVER_IMAGE")"

  [[ -n "$agent_source_sha" ]] || fail "agent image source sha is missing: ${AGENT_IMAGE}"
  [[ -n "$server_source_sha" ]] || fail "server image source sha is missing: ${SERVER_IMAGE}"
  if [[ "$agent_source_sha" != "$server_source_sha" ]]; then
    fail "agent/server image source sha differ: agent=${agent_source_sha}, server=${server_source_sha}"
  fi

  image_source_commit="$(release_git_commit_for_sha "$agent_source_sha")"
  [[ -n "$image_source_commit" ]] || fail "image source sha does not resolve to a git commit: ${agent_source_sha}"
  if ! git merge-base --is-ancestor "$image_source_commit" "$SOURCE_COMMIT"; then
    fail "image source commit is not an ancestor of the release manifest commit: ${agent_source_sha}"
  fi

  non_release_changes="$(release_non_release_changes_since "$image_source_commit" "$SOURCE_COMMIT")"
  if [[ -n "$non_release_changes" ]]; then
    fail "non-release files changed after image source commit ${agent_source_sha}: ${non_release_changes//$'\n'/, }"
  fi
}

require_bool "RELEASE_ALLOW_DIRTY" "$RELEASE_ALLOW_DIRTY"
require_bool "CHECK_REMOTE_TAGS" "$CHECK_REMOTE_TAGS"
require_bool "RUN_CHECKS" "$RUN_CHECKS"
require_bool "RUN_SLOW_CHECKS" "$RUN_SLOW_CHECKS"
require_bool "RUN_IMAGE_BUILD" "$RUN_IMAGE_BUILD"
require_clean_worktree
LOG_PREFIX=release-preflight \
  GIT_REMOTE="$GIT_REMOTE" \
  CHECK_REMOTE_TAGS="$CHECK_REMOTE_TAGS" \
  REMOTE_TAG_CHECK_TIMEOUT_SECONDS="$REMOTE_TAG_CHECK_TIMEOUT_SECONDS" \
  RELEASE_VERSION="$RELEASE_VERSION" \
  scripts/release/check-tag-available.sh
require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"
require_release_image_source

echo "[release-preflight] release version: ${RELEASE_VERSION}"
echo "[release-preflight] source commit: ${SOURCE_COMMIT}"
echo "[release-preflight] target arch: linux/${TARGETARCH}"
echo "[release-preflight] agent image: ${AGENT_IMAGE}"
echo "[release-preflight] server image: ${SERVER_IMAGE}"

if [[ "$RUN_CHECKS" == "1" ]]; then
  run scripts/ci/test-go.sh
  run npm --prefix ui ci
  run npm --prefix ui run build
  run npm --prefix ui run test:topology
  run npm --prefix ui audit --audit-level=moderate
  run env KUBECTL="$KUBECTL" scripts/ci/verify-deploy.sh
  run env KUBECTL="$KUBECTL" scripts/ci/test-release-scripts.sh
fi

if [[ "$RUN_SLOW_CHECKS" == "1" ]]; then
  run scripts/ci/test-arm64-compile.sh
  run scripts/ci/test-linux-agent.sh
  run scripts/ci/verify-generated-ebpf.sh
fi

if [[ "$RUN_IMAGE_BUILD" == "1" ]]; then
  run env TARGETARCH="$TARGETARCH" \
    AGENT_CI_IMAGE="nefi-agent:release-preflight-${SOURCE_SHORT_SHA}" \
    SERVER_CI_IMAGE="nefi-server:release-preflight-${SOURCE_SHORT_SHA}" \
    scripts/ci/build-images.sh
fi

require_clean_worktree

cat <<EOF
[release-preflight] PASS

Export these values for the release cut:

export RELEASE_VERSION="${RELEASE_VERSION}"
export AGENT_IMAGE="${AGENT_IMAGE}"
export SERVER_IMAGE="${SERVER_IMAGE}"

External-state steps, after explicit approval:

make agent-image AGENT_IMAGE="\${AGENT_IMAGE}" TARGETARCH="${TARGETARCH}"
make server-image SERVER_IMAGE="\${SERVER_IMAGE}" TARGETARCH="${TARGETARCH}"
make release-image-check AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
make release-pin AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
make deploy-verify
git add deploy && git commit -m "Pin ${RELEASE_VERSION} release images"
make deploy-diff-canary
make deploy-canary
make demo-test
make demo-overhead
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
make deploy-diff-prod
make deploy-prod
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
make release-evidence RELEASE_VERSION="\${RELEASE_VERSION}" AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
make release-status RELEASE_VERSION="\${RELEASE_VERSION}" AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
make release-gate RELEASE_VERSION="\${RELEASE_VERSION}" AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
git tag "\${RELEASE_VERSION}"
EOF
