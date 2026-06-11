#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

REGISTRY="${REGISTRY:-ghcr.io/gihongjo}"
TARGETARCH="${TARGETARCH:-amd64}"
KUBECTL="${KUBECTL:-kubectl}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
RELEASE_VERSION="${RELEASE_VERSION:-}"
RELEASE_ALLOW_DIRTY="${RELEASE_ALLOW_DIRTY:-0}"
CHECK_REMOTE_TAGS="${CHECK_REMOTE_TAGS:-1}"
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

require_release_version() {
  [[ -n "$RELEASE_VERSION" ]] || fail "RELEASE_VERSION is required, for example v0.1.0-mvp.1"
  [[ "$RELEASE_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-mvp\.[0-9]+$ ]] || \
    fail "RELEASE_VERSION must match vX.Y.Z-mvp.N, got: ${RELEASE_VERSION}"
  if git rev-parse -q --verify "refs/tags/${RELEASE_VERSION}" >/dev/null; then
    fail "git tag already exists: ${RELEASE_VERSION}"
  fi
  require_remote_tag_absent
}

require_remote_tag_absent() {
  if [[ "$CHECK_REMOTE_TAGS" == "0" ]]; then
    echo "[release-preflight] skipping remote tag check because CHECK_REMOTE_TAGS=0"
    return 0
  fi
  local remote_url
  remote_url="$(git remote get-url "$GIT_REMOTE" 2>/dev/null)" || fail "git remote not found for tag check: ${GIT_REMOTE}"

  local output rc
  set +e
  if [[ -z "${GIT_SSH_COMMAND:-}" && ( "$remote_url" == git@* || "$remote_url" == ssh://* ) ]]; then
    output="$(
      GIT_TERMINAL_PROMPT=0 \
      GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10 -o NumberOfPasswordPrompts=0" \
      git ls-remote --tags --exit-code "$GIT_REMOTE" "refs/tags/${RELEASE_VERSION}" 2>&1
    )"
  else
    output="$(
      GIT_TERMINAL_PROMPT=0 \
      git ls-remote --tags --exit-code "$GIT_REMOTE" "refs/tags/${RELEASE_VERSION}" 2>&1
    )"
  fi
  rc=$?
  set -e

  case "$rc" in
    0) fail "remote git tag already exists on ${GIT_REMOTE}: ${RELEASE_VERSION}" ;;
    2) return 0 ;;
    *) fail "failed to check remote git tag on ${GIT_REMOTE}: ${output}" ;;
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

require_bool "RELEASE_ALLOW_DIRTY" "$RELEASE_ALLOW_DIRTY"
require_bool "CHECK_REMOTE_TAGS" "$CHECK_REMOTE_TAGS"
require_bool "RUN_CHECKS" "$RUN_CHECKS"
require_bool "RUN_SLOW_CHECKS" "$RUN_SLOW_CHECKS"
require_bool "RUN_IMAGE_BUILD" "$RUN_IMAGE_BUILD"
require_clean_worktree
require_release_version
require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"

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
make deploy-diff-canary
make deploy-canary
make demo-test
make demo-overhead
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
make deploy-diff-prod
make deploy-prod
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
make release-evidence RELEASE_VERSION="\${RELEASE_VERSION}" AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
make release-gate RELEASE_VERSION="\${RELEASE_VERSION}" AGENT_IMAGE="\${AGENT_IMAGE}" SERVER_IMAGE="\${SERVER_IMAGE}"
git tag "\${RELEASE_VERSION}"
EOF
