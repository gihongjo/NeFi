#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
KUBE_NAMESPACE="${KUBE_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
RELEASE_VERSION="${RELEASE_VERSION:-}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
SOAK_DURATION_SECONDS="${SOAK_DURATION_SECONDS:-1800}"

timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
branch="$(git branch --show-current)"
commit="$(git rev-parse HEAD)"
short_commit="$(git rev-parse --short=7 HEAD)"

worktree_state="clean"
if ! git diff --quiet || ! git diff --cached --quiet || [[ -n "$(git status --short)" ]]; then
  worktree_state="dirty"
fi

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

live_deployment_image() {
  local deployment="$1"
  local container="$2"
  "$KUBECTL" -n "$KUBE_NAMESPACE" get "deployment/${deployment}" \
    -o "jsonpath={.spec.template.spec.containers[?(@.name==\"${container}\")].image}{\"\\n\"}" 2>/dev/null || true
}

live_daemonset_image() {
  local daemonset="$1"
  local container="$2"
  "$KUBECTL" -n "$KUBE_NAMESPACE" get "daemonset/${daemonset}" \
    -o "jsonpath={.spec.template.spec.containers[?(@.name==\"${container}\")].image}{\"\\n\"}" 2>/dev/null || true
}

rendered_agent_image="$(extract_rendered_image nefi-agent)"
rendered_server_image="$(extract_rendered_image nefi-server)"
live_agent_image="$(live_daemonset_image nefi-agent nefi-agent)"
live_server_image="$(live_deployment_image nefi-server nefi-server)"

expected_agent_image="${AGENT_IMAGE:-$rendered_agent_image}"
expected_server_image="${SERVER_IMAGE:-$rendered_server_image}"

image_match_agent="unknown"
image_match_server="unknown"
[[ -n "$live_agent_image" ]] && image_match_agent="$([[ "$live_agent_image" == "$expected_agent_image" ]] && echo yes || echo no)"
[[ -n "$live_server_image" ]] && image_match_server="$([[ "$live_server_image" == "$expected_server_image" ]] && echo yes || echo no)"

cat <<EOF
# nefi MVP Release Evidence

## Release

- collected_at: ${timestamp}
- release_version: ${RELEASE_VERSION:-TBD}
- branch: ${branch}
- source_commit: ${commit}
- source_short_sha: ${short_commit}
- worktree_state: ${worktree_state}

## Expected Images

- nefi-agent: ${expected_agent_image:-TBD}
- nefi-server: ${expected_server_image:-TBD}

## Manifest Pins

- prod nefi-agent: ${rendered_agent_image:-missing}
- prod nefi-server: ${rendered_server_image:-missing}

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

## Required Verification Commands

- [ ] \`make release-preflight RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1\`
- [ ] \`make release-image-check AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}\`
- [ ] \`make deploy-verify\`
- [ ] \`make demo-test\`
- [ ] \`make demo-overhead\`
- [ ] \`NEFI_SOAK_DURATION_SECONDS=${SOAK_DURATION_SECONDS} make demo-soak\`
- [ ] \`make release-gate RELEASE_VERSION=${RELEASE_VERSION:-v0.1.0-mvp.1} AGENT_IMAGE=${expected_agent_image:-<agent-image>} SERVER_IMAGE=${expected_server_image:-<server-image>}\`

## Verification Results

Record exact command output summaries here before creating the Git tag.

- release-preflight:
- release-image-check:
- deploy-verify:
- demo-test:
- demo-overhead:
- demo-soak:
- release-gate:

## Tag Gate

- [ ] source commit matches the pushed release images.
- [ ] manifest pins match the release images.
- [ ] live cluster images match the release images.
- [ ] smoke, overhead, and soak checks passed on the release images.
- [ ] release gate passed.
- [ ] no system/CNI restart increase was observed during soak.
- [ ] Git tag can be created on the verified release manifest commit.
EOF
