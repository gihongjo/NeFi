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

manifest_agent_match="$(release_match_state "$expected_agent_image" "$rendered_agent_image")"
manifest_server_match="$(release_match_state "$expected_server_image" "$rendered_server_image")"
live_agent_match="$(release_match_state "$expected_agent_image" "$live_agent_image")"
live_server_match="$(release_match_state "$expected_server_image" "$live_server_image")"
image_source_sha_match="$(release_match_state "$agent_image_source_sha" "$server_image_source_sha")"

blockers=()
[[ -n "$RELEASE_VERSION" ]] || blockers+=("release_version is missing")
[[ "$worktree_state" == "clean" ]] || blockers+=("worktree is dirty")
[[ -n "$expected_agent_image" ]] || blockers+=("expected agent image is missing")
[[ -n "$expected_server_image" ]] || blockers+=("expected server image is missing")
[[ "$manifest_agent_match" == "yes" ]] || blockers+=("prod manifest agent image does not match expected image")
[[ "$manifest_server_match" == "yes" ]] || blockers+=("prod manifest server image does not match expected image")
[[ "$live_agent_match" == "yes" ]] || blockers+=("live agent image does not match expected image")
[[ "$live_server_match" == "yes" ]] || blockers+=("live server image does not match expected image")

warnings=()
if [[ "$image_source_sha_match" == "no" ]]; then
  warnings+=("agent/server image source sha differ")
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

prod_manifest_agent_image: ${rendered_agent_image:-missing}
prod_manifest_server_image: ${rendered_server_image:-missing}
live_agent_image: ${live_agent_image:-unavailable}
live_server_image: ${live_server_image:-unavailable}

manifest_agent_matches_expected: ${manifest_agent_match}
manifest_server_matches_expected: ${manifest_server_match}
live_agent_matches_expected: ${live_agent_match}
live_server_matches_expected: ${live_server_match}
local_release_status_ready: ${local_release_status_ready}
release_gate_check: not_run
EOF

if [[ "${#blockers[@]}" -gt 0 ]]; then
  printf '\nblockers:\n'
  for blocker in "${blockers[@]}"; do
    printf -- '- %s\n' "$blocker"
  done
fi

if [[ "${#warnings[@]}" -gt 0 ]]; then
  printf '\nwarnings:\n'
  for warning in "${warnings[@]}"; do
    printf -- '- %s\n' "$warning"
  done
fi

cat <<EOF

external_state_steps_after_approval:
- make release-preflight RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1
- make agent-image AGENT_IMAGE=${expected_agent_image:-<agent-image>} TARGETARCH=amd64
- make server-image SERVER_IMAGE=${expected_server_image:-<server-image>} TARGETARCH=amd64
- make release-image-check AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- make release-pin AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}
- make deploy-verify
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
