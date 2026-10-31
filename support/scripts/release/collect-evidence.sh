#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

source support/scripts/release/status-lib.sh

KUBECTL="${KUBECTL:-kubectl}"
KUBE_NAMESPACE="${KUBE_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
DEMO_WORKLOADS_FILE="${DEMO_WORKLOADS_FILE:-support/deploy/demo-workloads.yaml}"
RELEASE_VERSION="${RELEASE_VERSION:-}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
SOAK_DURATION_SECONDS="${SOAK_DURATION_SECONDS:-1800}"

demo_manifest_images() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  awk '$1 == "image:" { print $2 }' "$file"
}

demo_manifest_unpinned_images() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  awk '
    $1 == "image:" && $2 !~ /@sha256:[0-9a-f]{64}$/ {
      print $2
    }
  ' "$file"
}

timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
branch="$(git branch --show-current)"
commit="$(git rev-parse HEAD)"
short_commit="$(git rev-parse --short=7 HEAD)"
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

image_match_agent="$(release_match_state "$expected_agent_image" "$live_agent_image")"
image_match_server="$(release_match_state "$expected_server_image" "$live_server_image")"
manifest_agent_match="$(release_match_state "$expected_agent_image" "$rendered_agent_image")"
manifest_server_match="$(release_match_state "$expected_server_image" "$rendered_server_image")"
image_source_sha_match="$(release_match_state "$agent_image_source_sha" "$server_image_source_sha")"
image_source_is_release_ancestor="$(release_ancestor_state "$image_source_commit" "$commit")"
post_image_source_changes_release_only="$(release_only_changes_state "$image_source_commit" "$commit")"

source_lineage_ready="$(release_source_lineage_ready \
  "$agent_image_source_sha" \
  "$server_image_source_sha" \
  "$image_source_sha_match" \
  "$image_source_commit" \
  "$image_source_is_release_ancestor" \
  "$post_image_source_changes_release_only")"
manifest_alignment_ready="$(release_pair_alignment_ready "$manifest_agent_match" "$manifest_server_match")"
live_alignment_ready="$(release_pair_alignment_ready "$image_match_agent" "$image_match_server")"
blockers="$(release_readiness_blockers \
  "$RELEASE_VERSION" \
  "$worktree_state" \
  "$expected_agent_image" \
  "$expected_server_image" \
  "$agent_image_source_sha" \
  "$server_image_source_sha" \
  "$image_source_sha_match" \
  "$image_source_commit" \
  "$image_source_is_release_ancestor" \
  "$post_image_source_changes_release_only" \
  "$manifest_agent_match" \
  "$manifest_server_match" \
  "$image_match_agent" \
  "$image_match_server")"

demo_manifest_image_list="$(demo_manifest_images "$DEMO_WORKLOADS_FILE")"
demo_manifest_unpinned_image_list="$(demo_manifest_unpinned_images "$DEMO_WORKLOADS_FILE")"
demo_manifest_images_digest_pinned="unknown"
if [[ -f "$DEMO_WORKLOADS_FILE" ]]; then
  demo_manifest_images_digest_pinned="yes"
  if [[ -n "$demo_manifest_unpinned_image_list" ]]; then
    demo_manifest_images_digest_pinned="no"
  fi
fi

cat <<EOF
# nefi MVP Release Evidence

## Release

- collected_at: ${timestamp}
- release_version: ${RELEASE_VERSION:-TBD}
- branch: ${branch}
- current_git_commit: ${commit}
- current_git_short_sha: ${short_commit}
- release_manifest_commit: ${commit}
- release_manifest_short_sha: ${short_commit}
- worktree_state: ${worktree_state}

## Expected Images

- nefi-agent: ${expected_agent_image:-TBD}
- nefi-server: ${expected_server_image:-TBD}
- nefi-agent source sha: ${agent_image_source_sha:-unknown}
- nefi-server source sha: ${server_image_source_sha:-unknown}
- agent/server source sha match: ${image_source_sha_match}
- image source commit: ${image_source_commit:-unknown}
- image source is release ancestor: ${image_source_is_release_ancestor}
- post image source changes release only: ${post_image_source_changes_release_only}

## Readiness Summary

- source_lineage_ready: ${source_lineage_ready}
- manifest_alignment_ready: ${manifest_alignment_ready}
- live_alignment_ready: ${live_alignment_ready}

## Release Blockers

\`\`\`text
${blockers:-none}
\`\`\`

## Manifest Pins

- prod nefi-agent: ${rendered_agent_image:-missing}
- prod nefi-server: ${rendered_server_image:-missing}
- prod agent matches expected: ${manifest_agent_match}
- prod server matches expected: ${manifest_server_match}

## Live Cluster Images

- namespace: ${KUBE_NAMESPACE}
- live nefi-agent: ${live_agent_image:-unavailable}
- live nefi-server: ${live_server_image:-unavailable}
- live agent matches expected: ${image_match_agent}
- live server matches expected: ${image_match_server}

## Rollout Status

\`\`\`text
$("$KUBECTL" -n "$KUBE_NAMESPACE" get deployment/nefi-server daemonset/nefi-agent -o wide 2>&1 || true)
\`\`\`

## Agent Pods

\`\`\`text
$("$KUBECTL" -n "$KUBE_NAMESPACE" get pods -l app=nefi-agent -o wide 2>&1 || true)
\`\`\`

## Demo Pods

\`\`\`text
$("$KUBECTL" -n "$DEMO_NAMESPACE" get pods -o wide 2>&1 || true)
\`\`\`

## Demo Manifest Images

- manifest: ${DEMO_WORKLOADS_FILE}
- images_digest_pinned: ${demo_manifest_images_digest_pinned}

\`\`\`text
${demo_manifest_image_list:-unavailable}
\`\`\`

## Demo Manifest Unpinned Images

\`\`\`text
${demo_manifest_unpinned_image_list:-none}
\`\`\`

## Required Verification Commands

- [ ] \`make release-preflight RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>} RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1\`
- [ ] \`make agent-image AGENT_IMAGE=${expected_agent_image:-<agent-image>} TARGETARCH=amd64\`
- [ ] \`make server-image SERVER_IMAGE=${expected_server_image:-<server-image>} TARGETARCH=amd64\`
- [ ] \`make release-image-check AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}\`
- [ ] \`make release-pin AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}\`
- [ ] \`make deploy-verify\`
- [ ] \`make release-commit-manifests AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>} RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1}\`
- [ ] \`make deploy-diff-canary\`
- [ ] \`make deploy-canary\`
- [ ] canary: \`make demo-test\`
- [ ] canary: \`make demo-overhead\`
- [ ] canary: \`NEFI_SOAK_DURATION_SECONDS=${SOAK_DURATION_SECONDS} make demo-soak\`
- [ ] \`make deploy-diff-prod\`
- [ ] \`make deploy-prod\`
- [ ] prod: \`NEFI_SOAK_DURATION_SECONDS=${SOAK_DURATION_SECONDS} make demo-soak\`
- [ ] \`make release-status RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}\`
- [ ] \`make release-gate RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}\`

## Verification Results

Record exact command output summaries here before creating the Git tag.

- release-preflight:
- agent-image:
- server-image:
- release-image-check:
- release-pin:
- deploy-verify:
- release-manifest-commit:
- deploy-diff-canary:
- deploy-canary:
- canary demo-test:
- canary demo-overhead:
- canary demo-soak:
- deploy-diff-prod:
- deploy-prod:
- prod demo-soak:
- release-status:
- release-gate:

## Tag Gate

- [ ] release manifest commit is the commit being tagged.
- [ ] pushed release image source sha is recorded and intentional.
- [ ] pushed release image source commit is an ancestor of the release manifest commit.
- [ ] commits after the image source commit only change release manifests or release documentation.
- [ ] manifest pins match the release images.
- [ ] live cluster images match the release images.
- [ ] smoke, overhead, and soak checks passed on the release images.
- [ ] release gate passed.
- [ ] no system/CNI restart increase was observed during soak.
- [ ] Git tag can be created on the verified release manifest commit.
EOF
