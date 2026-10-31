#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

RELEASE_VERSION="${RELEASE_VERSION:-}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
KUBECTL="${KUBECTL:-kubectl}"
tmp_files=()

cleanup_tmp_files() {
  local tmp_file

  for tmp_file in "${tmp_files[@]}"; do
    [[ -n "$tmp_file" ]] && rm -f "$tmp_file"
  done
}

trap cleanup_tmp_files EXIT

release_manifest_files=(
  support/deploy/base/agent-daemonset.yaml
  support/deploy/base/server-deployment.yaml
  support/deploy/overlays/canary/kustomization.yaml
  support/deploy/overlays/prod/kustomization.yaml
  support/deploy/agent-daemonset.yaml
  support/deploy/server-deployment.yaml
)

fail() {
  echo "[release-commit-manifests] $*" >&2
  exit 1
}

is_release_manifest_file() {
  local path="$1"
  local manifest_file

  for manifest_file in "${release_manifest_files[@]}"; do
    if [[ "$path" == "$manifest_file" ]]; then
      return 0
    fi
  done
  return 1
}

require_release_version() {
  [[ -n "$RELEASE_VERSION" ]] || fail "RELEASE_VERSION is required, for example v0.1.0-mvp.1"
  [[ "$RELEASE_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-mvp\.[0-9]+$ ]] || \
    fail "RELEASE_VERSION must match vX.Y.Z-mvp.N, got: ${RELEASE_VERSION}"
  if git rev-parse -q --verify "refs/tags/${RELEASE_VERSION}" >/dev/null; then
    fail "git tag already exists: ${RELEASE_VERSION}"
  fi
}

require_manifest_files_exist() {
  local manifest_file

  for manifest_file in "${release_manifest_files[@]}"; do
    [[ -f "$manifest_file" ]] || fail "release manifest file is missing: ${manifest_file}"
  done
}

require_no_unexpected_dirty_files() {
  local status_line
  local path
  local unexpected=()

  while IFS= read -r status_line; do
    [[ -n "$status_line" ]] || continue
    path="${status_line:3}"
    path="${path##* -> }"
    if ! is_release_manifest_file "$path"; then
      unexpected+=("$path")
    fi
  done < <(git status --porcelain=v1 --untracked-files=all)

  if [[ "${#unexpected[@]}" -gt 0 ]]; then
    fail "unexpected dirty files outside release manifest set: ${unexpected[*]}"
  fi
}

verify_expected_manifest_pins() {
  local verify_out

  if [[ -z "$AGENT_IMAGE" && -z "$SERVER_IMAGE" ]]; then
    return 0
  fi
  [[ -n "$AGENT_IMAGE" ]] || fail "AGENT_IMAGE is required when SERVER_IMAGE is set"
  [[ -n "$SERVER_IMAGE" ]] || fail "SERVER_IMAGE is required when AGENT_IMAGE is set"

  verify_out="$(mktemp)"
  tmp_files+=("$verify_out")
  if ! KUBECTL="$KUBECTL" AGENT_IMAGE="$AGENT_IMAGE" SERVER_IMAGE="$SERVER_IMAGE" support/scripts/ci/verify-deploy.sh >"$verify_out" 2>&1; then
    cat "$verify_out" >&2
    fail "release manifest pins do not match expected images"
  fi
}

commit_release_manifest_changes() {
  git add -- "${release_manifest_files[@]}"

  if git diff --cached --quiet -- "${release_manifest_files[@]}"; then
    echo "[release-commit-manifests] no release manifest changes to commit"
    return 0
  fi

  git commit -m "Pin ${RELEASE_VERSION} release images" -- "${release_manifest_files[@]}"
}

require_release_version
require_manifest_files_exist
require_no_unexpected_dirty_files
verify_expected_manifest_pins
commit_release_manifest_changes
