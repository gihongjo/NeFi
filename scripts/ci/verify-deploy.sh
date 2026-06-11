#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

for manifest in agent-daemonset.yaml server-deployment.yaml; do
  if ! cmp -s "deploy/${manifest}" "deploy/base/${manifest}"; then
    echo "[ci] deploy/${manifest} and deploy/base/${manifest} differ" >&2
    echo "[ci] keep the compatibility flat YAML in sync with the kustomize base" >&2
    exit 1
  fi
done

render() {
  local path="$1"
  local out="$2"
  echo "[ci] rendering ${path}"
  "$KUBECTL" kustomize "$path" > "$out"
}

require_text() {
  local file="$1"
  local text="$2"
  local reason="$3"
  if ! grep -Fq "$text" "$file"; then
    echo "[ci] missing ${reason}: ${text}" >&2
    return 1
  fi
}

reject_text() {
  local file="$1"
  local text="$2"
  local reason="$3"
  if grep -Fq "$text" "$file"; then
    echo "[ci] unexpected ${reason}: ${text}" >&2
    return 1
  fi
}

client_dry_run() {
  local file="$1"
  echo "[ci] kubectl client dry-run: ${file}"
  "$KUBECTL" apply --dry-run=client --validate=false -f "$file" >/dev/null
}

server_dry_run() {
  local file="$1"
  if [[ "${NEFI_K8S_SERVER_DRY_RUN:-0}" != "1" ]]; then
    return 0
  fi
  echo "[ci] kubectl server dry-run: ${file}"
  "$KUBECTL" apply --dry-run=server -f "$file" >/dev/null
}

extract_component_image() {
  local file="$1"
  local component="$2"
  local reason="$3"
  local image
  image="$(
    awk -v component="$component" '
      $1 == "image:" {
        name = $2
        sub(/^.*\//, "", name)
        if (name ~ ("^" component ":")) {
          print $2
          exit
        }
      }
    ' "$file"
  )"
  if [[ -z "$image" ]]; then
    echo "[ci] missing ${reason} in ${file}" >&2
    return 1
  fi
  printf '%s\n' "$image"
}

reject_latest_image() {
  local image="$1"
  local reason="$2"
  if [[ "$image" == *":latest" ]]; then
    echo "[ci] ${reason} must not use latest tag: ${image}" >&2
    return 1
  fi
}

base_render="$tmp_dir/base.yaml"
canary_render="$tmp_dir/canary.yaml"
prod_render="$tmp_dir/prod.yaml"

render deploy "$base_render"
render deploy/overlays/canary "$canary_render"
render deploy/overlays/prod "$prod_render"

if [[ -z "$AGENT_IMAGE" ]]; then
  AGENT_IMAGE="$(extract_component_image "$prod_render" "nefi-agent" "prod agent image")"
fi
if [[ -z "$SERVER_IMAGE" ]]; then
  SERVER_IMAGE="$(extract_component_image "$prod_render" "nefi-server" "prod server image")"
fi

echo "[ci] expected agent image: ${AGENT_IMAGE}"
echo "[ci] expected server image: ${SERVER_IMAGE}"

reject_latest_image "$AGENT_IMAGE" "agent image pin"
reject_latest_image "$SERVER_IMAGE" "server image pin"

for file in "$base_render" "$canary_render" "$prod_render"; do
  require_text "$file" "image: ${AGENT_IMAGE}" "agent image pin"
  require_text "$file" "image: ${SERVER_IMAGE}" "server image pin"
  client_dry_run "$file"
  server_dry_run "$file"
done

require_text "$canary_render" "nefi-agent: enabled" "canary node selector"
reject_text "$prod_render" "nefi-agent: enabled" "prod node selector"

echo "[ci] deploy manifests are reproducible"
