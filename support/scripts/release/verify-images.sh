#!/usr/bin/env bash
set -euo pipefail

DOCKER="${DOCKER:-docker}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"

fail() {
  echo "[release-image-check] $*" >&2
  exit 1
}

info() {
  echo "[release-image-check] $*"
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

inspect_image() {
  local name="$1"
  local image="$2"

  info "checking ${name} image: ${image}"
  if ! "$DOCKER" buildx imagetools inspect "$image" >/dev/null; then
    fail "${name} image not available in registry: ${image}"
  fi
  info "${name} image available: ${image}"
}

command -v "$DOCKER" >/dev/null 2>&1 || fail "docker command not found: ${DOCKER}"
require_image "$AGENT_IMAGE" "nefi-agent"
require_image "$SERVER_IMAGE" "nefi-server"

inspect_image "agent" "$AGENT_IMAGE"
inspect_image "server" "$SERVER_IMAGE"
info "PASS"
