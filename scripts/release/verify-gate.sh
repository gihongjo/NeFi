#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
KUBE_NAMESPACE="${KUBE_NAMESPACE:-nefi}"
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

require_release_version
require_clean_worktree
require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"

info "release version: ${RELEASE_VERSION}"
info "source commit: $(git rev-parse HEAD)"
info "agent image: ${AGENT_IMAGE}"
info "server image: ${SERVER_IMAGE}"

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
