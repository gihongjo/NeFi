#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

source scripts/release/status-lib.sh

KUBECTL="${KUBECTL:-kubectl}"
KUBE_NAMESPACE="${KUBE_NAMESPACE:-nefi}"
RELEASE_VERSION="${RELEASE_VERSION:-}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"

timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
branch="$(git branch --show-current 2>/dev/null || true)"
commit="$(git rev-parse HEAD 2>/dev/null || true)"
short_commit="$(git rev-parse --short=7 HEAD 2>/dev/null || true)"
worktree_state="$(release_worktree_state)"

rendered_agent_image="$(release_extract_rendered_image "$KUBECTL" nefi-agent)"
rendered_server_image="$(release_extract_rendered_image "$KUBECTL" nefi-server)"
live_agent_image="$(release_live_daemonset_image "$KUBECTL" "$KUBE_NAMESPACE" nefi-agent nefi-agent)"
live_server_image="$(release_live_deployment_image "$KUBECTL" "$KUBE_NAMESPACE" nefi-server nefi-server)"

expected_agent_image="${AGENT_IMAGE:-$rendered_agent_image}"
expected_server_image="${SERVER_IMAGE:-$rendered_server_image}"
agent_image_source_sha="$(release_image_source_sha "$expected_agent_image")"
server_image_source_sha="$(release_image_source_sha "$expected_server_image")"
image_source_commit=""
if [[ -n "$agent_image_source_sha" && "$agent_image_source_sha" == "$server_image_source_sha" ]]; then
  image_source_commit="$(release_git_commit_for_sha "$agent_image_source_sha")"
fi

manifest_agent_match="$(release_match_state "$expected_agent_image" "$rendered_agent_image")"
manifest_server_match="$(release_match_state "$expected_server_image" "$rendered_server_image")"
live_agent_match="$(release_match_state "$expected_agent_image" "$live_agent_image")"
live_server_match="$(release_match_state "$expected_server_image" "$live_server_image")"
image_source_sha_match="$(release_match_state "$agent_image_source_sha" "$server_image_source_sha")"
image_source_is_release_ancestor="$(release_ancestor_state "$image_source_commit" "$commit")"
post_image_source_changes_release_only="$(release_only_changes_state "$image_source_commit" "$commit")"
non_release_changes_after_image_source="$(release_non_release_changes_since "$image_source_commit" "$commit")"

blockers=()
[[ -n "$RELEASE_VERSION" ]] || blockers+=("release_version is missing")
[[ "$worktree_state" == "clean" ]] || blockers+=("worktree is dirty")
[[ -n "$expected_agent_image" ]] || blockers+=("expected agent image is missing")
[[ -n "$expected_server_image" ]] || blockers+=("expected server image is missing")
[[ -n "$agent_image_source_sha" ]] || blockers+=("expected agent image source sha is missing")
[[ -n "$server_image_source_sha" ]] || blockers+=("expected server image source sha is missing")
[[ "$image_source_sha_match" == "yes" ]] || blockers+=("agent/server image source sha differ")
[[ -n "$image_source_commit" ]] || blockers+=("expected image source sha does not resolve to a git commit")
[[ "$image_source_is_release_ancestor" == "yes" ]] || blockers+=("expected image source commit is not an ancestor of the release manifest commit")
[[ "$post_image_source_changes_release_only" == "yes" ]] || blockers+=("non-release files changed after the expected image source commit")
[[ "$manifest_agent_match" == "yes" ]] || blockers+=("prod manifest agent image does not match expected image")
[[ "$manifest_server_match" == "yes" ]] || blockers+=("prod manifest server image does not match expected image")
[[ "$live_agent_match" == "yes" ]] || blockers+=("live agent image does not match expected image")
[[ "$live_server_match" == "yes" ]] || blockers+=("live server image does not match expected image")

source_lineage_ready="no"
if [[ -n "$agent_image_source_sha" && -n "$server_image_source_sha" &&
      "$image_source_sha_match" == "yes" &&
      -n "$image_source_commit" &&
      "$image_source_is_release_ancestor" == "yes" &&
      "$post_image_source_changes_release_only" == "yes" ]]; then
  source_lineage_ready="yes"
fi

manifest_alignment_ready="no"
if [[ "$manifest_agent_match" == "yes" && "$manifest_server_match" == "yes" ]]; then
  manifest_alignment_ready="yes"
fi

live_alignment_ready="no"
if [[ "$live_agent_match" == "yes" && "$live_server_match" == "yes" ]]; then
  live_alignment_ready="yes"
fi

local_release_status_ready="no"
if [[ "${#blockers[@]}" -eq 0 ]]; then
  local_release_status_ready="yes"
fi

cat <<EOF
# nefi release status

collected_at: ${timestamp}
release_version: ${RELEASE_VERSION:-TBD}
branch: ${branch:-unknown}
current_git_commit: ${commit:-unknown}
current_git_short_sha: ${short_commit:-unknown}
release_manifest_commit: ${commit:-unknown}
release_manifest_short_sha: ${short_commit:-unknown}
worktree_state: ${worktree_state}
kube_namespace: ${KUBE_NAMESPACE}

expected_agent_image: ${expected_agent_image:-missing}
expected_server_image: ${expected_server_image:-missing}
expected_agent_image_source_sha: ${agent_image_source_sha:-unknown}
expected_server_image_source_sha: ${server_image_source_sha:-unknown}
expected_image_source_sha_match: ${image_source_sha_match}
expected_image_source_commit: ${image_source_commit:-unknown}
expected_image_source_is_release_ancestor: ${image_source_is_release_ancestor}
post_image_source_changes_release_only: ${post_image_source_changes_release_only}

prod_manifest_agent_image: ${rendered_agent_image:-missing}
prod_manifest_server_image: ${rendered_server_image:-missing}
live_agent_image: ${live_agent_image:-unavailable}
live_server_image: ${live_server_image:-unavailable}

manifest_agent_matches_expected: ${manifest_agent_match}
manifest_server_matches_expected: ${manifest_server_match}
live_agent_matches_expected: ${live_agent_match}
live_server_matches_expected: ${live_server_match}
source_lineage_ready: ${source_lineage_ready}
manifest_alignment_ready: ${manifest_alignment_ready}
live_alignment_ready: ${live_alignment_ready}
local_release_status_ready: ${local_release_status_ready}
release_gate_check: not_run
EOF

if [[ "${#blockers[@]}" -gt 0 ]]; then
  printf '\nblockers:\n'
  for blocker in "${blockers[@]}"; do
    printf -- '- %s\n' "$blocker"
  done
fi

if [[ -n "$non_release_changes_after_image_source" ]]; then
  printf '\nnon_release_changes_after_image_source:\n'
  while IFS= read -r changed_path; do
    [[ -n "$changed_path" ]] || continue
    printf -- '- %s\n' "$changed_path"
  done <<<"$non_release_changes_after_image_source"
fi

cat <<EOF

external_state_steps_after_approval:
- make release-preflight RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>} RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1
- make agent-image AGENT_IMAGE=${expected_agent_image:-<agent-image>} TARGETARCH=amd64
- make server-image SERVER_IMAGE=${expected_server_image:-<server-image>} TARGETARCH=amd64
- make release-image-check AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- make release-pin AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- make deploy-verify
- make release-commit-manifests AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>} RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1}
- make deploy-diff-canary
- make deploy-canary
- make demo-test
- make demo-overhead
- NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
- make deploy-diff-prod
- make deploy-prod
- NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
- make release-evidence RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- make release-status RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- make release-gate RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- git tag ${RELEASE_VERSION:-v0.1.0-mvp.1}
EOF
