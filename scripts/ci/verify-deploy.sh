#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
AGENT_IMAGE="${AGENT_IMAGE:-ghcr.io/gihongjo/nefi-agent:grpc-attach-telemetry-20260611220500-0d90bfe}"
SERVER_IMAGE="${SERVER_IMAGE:-ghcr.io/gihongjo/nefi-server:grpc-attach-telemetry-20260611220500-0d90bfe}"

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

base_render="$tmp_dir/base.yaml"
canary_render="$tmp_dir/canary.yaml"
prod_render="$tmp_dir/prod.yaml"

render deploy "$base_render"
render deploy/overlays/canary "$canary_render"
render deploy/overlays/prod "$prod_render"

for file in "$base_render" "$canary_render" "$prod_render"; do
  require_text "$file" "image: ${AGENT_IMAGE}" "agent image pin"
  require_text "$file" "image: ${SERVER_IMAGE}" "server image pin"
  client_dry_run "$file"
  server_dry_run "$file"
done

require_text "$canary_render" "nefi-agent: enabled" "canary node selector"
reject_text "$prod_render" "nefi-agent: enabled" "prod node selector"

echo "[ci] deploy manifests are reproducible"
