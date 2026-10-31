#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
KUBECTL="${KUBECTL:-kubectl}"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

fail() {
  echo "[release-pin] $*" >&2
  exit 1
}

require_image() {
  local image="$1"
  local component="$2"
  [[ -n "$image" ]] || fail "${component} image is required"
  [[ "$image" == *"/${component}:"* || "$image" == "${component}:"* ]] || fail "${component} image must include /${component}:tag: ${image}"
  [[ "$image" == *":"* ]] || fail "${component} image must include an explicit tag: ${image}"
  [[ "$image" != *":latest" ]] || fail "${component} image must not use latest: ${image}"
  [[ "$image" != *@* ]] || fail "${component} image must be tag-based, not digest-based: ${image}"
}

image_tag() {
  local image="$1"
  printf '%s\n' "${image##*:}"
}

replace_image_line() {
  local file="$1"
  local component="$2"
  local image="$3"
  local tmp
  tmp="$(mktemp)"
  awk -v component="$component" -v image="$image" '
    $1 == "image:" && $2 ~ ("/" component ":|" component ":") {
      indent = substr($0, 1, index($0, "image:") - 1)
      print indent "image: " image
      next
    }
    { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

replace_overlay_tag() {
  local file="$1"
  local component="$2"
  local tag="$3"
  local tmp
  tmp="$(mktemp)"
  awk -v component="$component" -v tag="$tag" '
    $1 == "-" && $2 == "name:" && $3 ~ ("/" component "$|" component "$") {
      in_component = 1
      print
      next
    }
    in_component && $1 == "newTag:" {
      indent = substr($0, 1, index($0, "newTag:") - 1)
      print indent "newTag: " tag
      in_component = 0
      next
    }
    { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

verify_rendered_pins() {
  local verify_out="$tmp_dir/verify-deploy.out"
  if ! KUBECTL="$KUBECTL" AGENT_IMAGE="$AGENT_IMAGE" SERVER_IMAGE="$SERVER_IMAGE" support/scripts/ci/verify-deploy.sh >"$verify_out" 2>&1; then
    cat "$verify_out" >&2
    exit 1
  fi
}

require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"

agent_tag="$(image_tag "$AGENT_IMAGE")"
server_tag="$(image_tag "$SERVER_IMAGE")"

for file in support/deploy/base/agent-daemonset.yaml support/deploy/agent-daemonset.yaml; do
  replace_image_line "$file" "nefi-agent" "$AGENT_IMAGE"
done

for file in support/deploy/base/server-deployment.yaml support/deploy/server-deployment.yaml; do
  replace_image_line "$file" "nefi-server" "$SERVER_IMAGE"
done

for file in support/deploy/overlays/canary/kustomization.yaml support/deploy/overlays/prod/kustomization.yaml; do
  replace_overlay_tag "$file" "nefi-agent" "$agent_tag"
  replace_overlay_tag "$file" "nefi-server" "$server_tag"
done

verify_rendered_pins

echo "[release-pin] updated agent image: ${AGENT_IMAGE}"
echo "[release-pin] updated server image: ${SERVER_IMAGE}"
