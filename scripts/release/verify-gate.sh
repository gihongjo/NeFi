#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

source scripts/release/status-lib.sh

KUBECTL="${KUBECTL:-kubectl}"
DOCKER="${DOCKER:-docker}"
KUBE_NAMESPACE="${KUBE_NAMESPACE:-nefi}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
CHECK_REMOTE_TAGS="${CHECK_REMOTE_TAGS:-1}"
REMOTE_TAG_CHECK_TIMEOUT_SECONDS="${REMOTE_TAG_CHECK_TIMEOUT_SECONDS:-15}"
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

require_bool() {
  local name="$1"
  local value="$2"
  case "$value" in
    0|1) ;;
    *) fail "${name} must be 0 or 1, got: ${value}" ;;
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

require_release_image_source() {
  local current_commit="$1"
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
  if ! git merge-base --is-ancestor "$image_source_commit" "$current_commit"; then
    fail "image source commit is not an ancestor of the release manifest commit: ${agent_source_sha}"
  fi

  non_release_changes="$(release_non_release_changes_since "$image_source_commit" "$current_commit")"
  if [[ -n "$non_release_changes" ]]; then
    fail "non-release files changed after image source commit ${agent_source_sha}: ${non_release_changes//$'\n'/, }"
  fi

  info "image source commit: ${image_source_commit}"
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
LOG_PREFIX=release-gate \
  GIT_REMOTE="$GIT_REMOTE" \
  CHECK_REMOTE_TAGS="$CHECK_REMOTE_TAGS" \
  REMOTE_TAG_CHECK_TIMEOUT_SECONDS="$REMOTE_TAG_CHECK_TIMEOUT_SECONDS" \
  RELEASE_VERSION="$RELEASE_VERSION" \
  scripts/release/check-tag-available.sh
require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"

current_commit="$(git rev-parse HEAD)"
info "release version: ${RELEASE_VERSION}"
info "source commit: ${current_commit}"
info "agent image: ${AGENT_IMAGE}"
info "server image: ${SERVER_IMAGE}"
require_release_image_source "$current_commit"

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
