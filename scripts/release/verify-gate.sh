#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
DOCKER="${DOCKER:-docker}"
KUBE_NAMESPACE="${KUBE_NAMESPACE:-nefi}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
CHECK_REMOTE_TAGS="${CHECK_REMOTE_TAGS:-1}"
RELEASE_VERSION="${RELEASE_VERSION:-}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
ROLLOUT_TIMEOUT="${ROLLOUT_TIMEOUT:-60s}"

fail() {
  echo "[release-gate] $*" >&2
  exit 1
}

info() {
  echo "[release-gate] $*"
}

require_clean_worktree() {
  if ! git diff --quiet || ! git diff --cached --quiet || [[ -n "$(git status --short)" ]]; then
    fail "working tree must be clean before creating the release tag"
  fi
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

require_bool() {
  local name="$1"
  local value="$2"
  case "$value" in
    0|1) ;;
    *) fail "${name} must be 0 or 1, got: ${value}" ;;
  esac
}

require_remote_tag_absent() {
  if [[ "$CHECK_REMOTE_TAGS" == "0" ]]; then
    info "skipping remote tag check because CHECK_REMOTE_TAGS=0"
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

extract_rendered_image() {
  local component="$1"
  "$KUBECTL" kustomize deploy/overlays/prod | awk -v component="$component" '
    $1 == "image:" {
      image = $2
      sub(/^.*\//, "", image)
      if (image ~ ("^" component ":")) {
        print $2
        exit
      }
    }
  '
}

require_equal() {
  local name="$1"
  local expected="$2"
  local actual="$3"
  [[ -n "$actual" ]] || fail "${name} is missing"
  if [[ "$actual" != "$expected" ]]; then
    fail "${name} mismatch: expected ${expected}, got ${actual}"
  fi
}

live_deployment_image() {
  local deployment="$1"
  local container="$2"
  "$KUBECTL" -n "$KUBE_NAMESPACE" get "deployment/${deployment}" \
    -o "jsonpath={.spec.template.spec.containers[?(@.name==\"${container}\")].image}{\"\\n\"}"
}

live_daemonset_image() {
  local daemonset="$1"
  local container="$2"
  "$KUBECTL" -n "$KUBE_NAMESPACE" get "daemonset/${daemonset}" \
    -o "jsonpath={.spec.template.spec.containers[?(@.name==\"${container}\")].image}{\"\\n\"}"
}

require_bool "CHECK_REMOTE_TAGS" "$CHECK_REMOTE_TAGS"
require_clean_worktree
require_release_version
require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"

info "release version: ${RELEASE_VERSION}"
info "source commit: $(git rev-parse HEAD)"
info "agent image: ${AGENT_IMAGE}"
info "server image: ${SERVER_IMAGE}"

info "checking release image availability"
DOCKER="$DOCKER" AGENT_IMAGE="$AGENT_IMAGE" SERVER_IMAGE="$SERVER_IMAGE" \
  scripts/release/verify-images.sh

info "verifying manifest reproducibility"
KUBECTL="$KUBECTL" AGENT_IMAGE="$AGENT_IMAGE" SERVER_IMAGE="$SERVER_IMAGE" scripts/ci/verify-deploy.sh

rendered_agent_image="$(extract_rendered_image nefi-agent)"
rendered_server_image="$(extract_rendered_image nefi-server)"
require_equal "prod manifest agent image" "$AGENT_IMAGE" "$rendered_agent_image"
require_equal "prod manifest server image" "$SERVER_IMAGE" "$rendered_server_image"

info "checking rollout status"
"$KUBECTL" -n "$KUBE_NAMESPACE" rollout status deployment/nefi-server --timeout="$ROLLOUT_TIMEOUT"
"$KUBECTL" -n "$KUBE_NAMESPACE" rollout status daemonset/nefi-agent --timeout="$ROLLOUT_TIMEOUT"

live_agent_image="$(live_daemonset_image nefi-agent nefi-agent)"
live_server_image="$(live_deployment_image nefi-server nefi-server)"
require_equal "live agent image" "$AGENT_IMAGE" "$live_agent_image"
require_equal "live server image" "$SERVER_IMAGE" "$live_server_image"

info "PASS: release gate is clear for ${RELEASE_VERSION}"
