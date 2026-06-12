#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
DEMO_WORKLOADS_FILE="${DEMO_WORKLOADS_FILE:-deploy/demo-workloads.yaml}"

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
  if ! grep -Fq -- "$text" "$file"; then
    echo "[ci] missing ${reason}: ${text}" >&2
    return 1
  fi
}

reject_text() {
  local file="$1"
  local text="$2"
  local reason="$3"
  if grep -Fq -- "$text" "$file"; then
    echo "[ci] unexpected ${reason}: ${text}" >&2
    return 1
  fi
}

extract_config_value() {
  local file="$1"
  local key="$2"
  awk -v key="${key}:" '
    $1 == key {
      sub(/^[^:]+:[[:space:]]*/, "", $0)
      gsub(/^"|"$/, "", $0)
      print
      exit
    }
  ' "$file"
}

csv_contains() {
  local csv="$1"
  local expected="$2"
  local value
  local -a values

  IFS=',' read -r -a values <<<"$csv"
  for value in "${values[@]}"; do
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    if [[ "$value" == "$expected" ]]; then
      return 0
    fi
  done
  return 1
}

require_csv_value() {
  local csv="$1"
  local expected="$2"
  local reason="$3"

  if ! csv_contains "$csv" "$expected"; then
    echo "[ci] missing ${reason}: ${expected}" >&2
    return 1
  fi
}

reject_system_grpc_targets() {
  local targets="$1"
  local target namespace system_namespace
  local -a values
  local system_namespaces=(
    kube-system
    kube-public
    kube-node-lease
    nefi
    calico-system
    tigera-operator
  )

  IFS=',' read -r -a values <<<"$targets"
  for target in "${values[@]}"; do
    target="${target#"${target%%[![:space:]]*}"}"
    target="${target%"${target##*[![:space:]]}"}"
    [[ -n "$target" ]] || continue
    if [[ "$target" != */* ]]; then
      echo "[ci] grpc_uprobe_targets entries must be namespace/workload: ${target}" >&2
      return 1
    fi
    namespace="${target%%/*}"
    for system_namespace in "${system_namespaces[@]}"; do
      if [[ "$namespace" == "$system_namespace" ]]; then
        echo "[ci] grpc_uprobe_targets must not target system/CNI namespace: ${target}" >&2
        return 1
      fi
    done
  done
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

require_digest_manifest_images() {
  local file="$1"
  local reason="$2"
  local unpinned_images

  unpinned_images="$(
    awk '
      $1 == "image:" && $2 !~ /@sha256:[0-9a-f]{64}$/ {
        print $2
      }
    ' "$file"
  )"
  if [[ -n "$unpinned_images" ]]; then
    echo "[ci] ${reason} images must be digest-pinned:" >&2
    echo "$unpinned_images" >&2
    return 1
  fi
}

require_agent_settings() {
  local file="$1"
  local trace_scope
  local exclude_namespaces
  local deny_processes
  local grpc_uprobe_targets

  require_text "$file" "name: nefi-agent-config" "agent settings ConfigMap"
  require_text "$file" "trace_scope:" "agent trace scope setting"
  require_text "$file" "exclude_namespaces:" "agent namespace exclude setting"
  require_text "$file" "deny_processes:" "agent process deny setting"
  require_text "$file" "allowed_pid_refresh_interval:" "agent PID refresh setting"
  require_text "$file" "enable_grpc_uprobe:" "agent gRPC uprobe enable setting"
  require_text "$file" "grpc_uprobe_targets:" "agent gRPC uprobe target setting"
  require_text "$file" '--trace-scope=$(NEFI_TRACE_SCOPE)' "agent trace scope arg"
  require_text "$file" '--exclude-namespaces=$(NEFI_EXCLUDE_NAMESPACES)' "agent namespace exclude arg"
  require_text "$file" '--deny-processes=$(NEFI_DENY_PROCESSES)' "agent process deny arg"
  require_text "$file" '--allowed-pid-refresh-interval=$(NEFI_ALLOWED_PID_REFRESH_INTERVAL)' "agent PID refresh arg"
  require_text "$file" '--enable-grpc-uprobe=$(NEFI_ENABLE_GRPC_UPROBE)' "agent gRPC uprobe enable arg"
  require_text "$file" '--grpc-uprobe-targets=$(NEFI_GRPC_UPROBE_TARGETS)' "agent gRPC uprobe target arg"
  require_text "$file" '--enable-openssl-uprobe=false' "agent OpenSSL uprobe disabled arg"
  require_text "$file" '--dangerously-enable-gotls-uprobe=false' "agent Go TLS uprobe disabled arg"

  trace_scope="$(extract_config_value "$file" trace_scope)"
  exclude_namespaces="$(extract_config_value "$file" exclude_namespaces)"
  deny_processes="$(extract_config_value "$file" deny_processes)"
  grpc_uprobe_targets="$(extract_config_value "$file" grpc_uprobe_targets)"

  if [[ "$trace_scope" != "all-app-namespaces" ]]; then
    echo "[ci] trace_scope must remain all-app-namespaces for MVP topology coverage, got: ${trace_scope}" >&2
    return 1
  fi

  for namespace in kube-system kube-public kube-node-lease nefi calico-system tigera-operator; do
    require_csv_value "$exclude_namespaces" "$namespace" "excluded namespace"
  done
  for process in calico\* kubelet containerd containerd-shim\* dockerd etcd kube-proxy coredns kube-apiserver kube-controller-manager kube-scheduler; do
    require_csv_value "$deny_processes" "$process" "denied process"
  done
  reject_system_grpc_targets "$grpc_uprobe_targets"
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
  require_agent_settings "$file"
  client_dry_run "$file"
  server_dry_run "$file"
done

require_text "$canary_render" "nefi-agent: enabled" "canary node selector"
reject_text "$prod_render" "nefi-agent: enabled" "prod node selector"

require_digest_manifest_images "$DEMO_WORKLOADS_FILE" "demo workloads"
client_dry_run "$DEMO_WORKLOADS_FILE"
server_dry_run "$DEMO_WORKLOADS_FILE"

echo "[ci] deploy manifests are reproducible"
