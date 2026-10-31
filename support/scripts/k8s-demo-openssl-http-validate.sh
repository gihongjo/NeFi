#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

KUBECTL="${KUBECTL:-kubectl}"
MAKE_BIN="${MAKE_BIN:-make}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
AGENT_DAEMONSET="${NEFI_AGENT_DAEMONSET:-nefi-agent}"
AGENT_CONTAINER="${NEFI_AGENT_CONTAINER:-nefi-agent}"
AGENT_IMAGE="${AGENT_IMAGE:-}"
SERVER_DEPLOYMENT="${NEFI_SERVER_DEPLOYMENT:-nefi-server}"
SERVER_CONTAINER="${NEFI_SERVER_CONTAINER:-nefi-server}"
SERVER_IMAGE="${SERVER_IMAGE:-}"
CAPTURE_SIDE="${NEFI_OPENSSL_HTTP_CAPTURE_SIDE:-server}"
EXPECT_GRPC="${NEFI_OPENSSL_HTTP_EXPECT_GRPC:-0}"
OVERHEAD_PROTOCOL="${NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL:-openssl-http}"
DEMO_UP_TARGET="${NEFI_OPENSSL_DEMO_UP_TARGET:-demo-openssl-http-up}"
DEMO_DOWN_TARGET="${NEFI_OPENSSL_DEMO_DOWN_TARGET:-demo-openssl-http-down}"
SMOKE_SCRIPT="${NEFI_OPENSSL_SMOKE_SCRIPT:-support/scripts/k8s-openssl-http-smoke.sh}"
RECONNECT_TARGET="${NEFI_OPENSSL_RECONNECT_TARGET:-}"
RUN_SOAK="${RUN_SOAK:-1}"
OVERHEAD_DURATION_SECONDS="${NEFI_OPENSSL_HTTP_OVERHEAD_DURATION_SECONDS:-30}"
SOAK_DURATION_SECONDS="${NEFI_OPENSSL_HTTP_SOAK_DURATION_SECONDS:-60}"
MAX_AGENT_CPU="${NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES:-250}"
MAX_AGENT_MEMORY="${NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB:-256}"
MAX_SERVER_CPU="${NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES:-500}"
MAX_SERVER_MEMORY="${NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB:-512}"
MAX_AGENT_CPU_DELTA="${NEFI_OPENSSL_HTTP_MAX_AGENT_CPU_DELTA_MILLICORES:-100}"
MAX_AGENT_MEMORY_DELTA="${NEFI_OPENSSL_HTTP_MAX_AGENT_MEMORY_DELTA_MIB:-64}"
MAX_SERVER_CPU_DELTA="${NEFI_OPENSSL_HTTP_MAX_SERVER_CPU_DELTA_MILLICORES:-100}"
MAX_SERVER_MEMORY_DELTA="${NEFI_OPENSSL_HTTP_MAX_SERVER_MEMORY_DELTA_MIB:-64}"

case "$CAPTURE_SIDE" in
  server) default_target="${DEMO_NAMESPACE}/openssl-http-target" ;;
  client) default_target="${DEMO_NAMESPACE}/openssl-http-client" ;;
  *)
    echo "[openssl-http] NEFI_OPENSSL_HTTP_CAPTURE_SIDE must be server or client, got: ${CAPTURE_SIDE}" >&2
    exit 2
    ;;
esac
TARGET_WORKLOAD="${NEFI_OPENSSL_HTTP_TARGET:-$default_target}"

bool_enabled() {
  case "${2,,}" in
    1|true|yes|on) return 0 ;;
    0|false|no|off) return 1 ;;
    *) echo "[openssl-http] $1 must be 0/1 or true/false, got: $2" >&2; exit 2 ;;
  esac
}

positive_integer() {
  [[ "$2" =~ ^[0-9]+$ ]] && (( "$2" > 0 )) || {
    echo "[openssl-http] $1 must be a positive integer, got: $2" >&2
    exit 2
  }
}

validate_image() {
  local name="$1"
  local image="$2"
  [[ -n "$image" ]] || {
    echo "[openssl-http] ${name} is required" >&2
    exit 2
  }
  if [[ "$image" == *:latest || "$image" != *:* && "$image" != *@sha256:* ]]; then
    echo "[openssl-http] ${name} must use an immutable non-latest tag or digest: ${image}" >&2
    exit 2
  fi
}

validate_image AGENT_IMAGE "$AGENT_IMAGE"
validate_image SERVER_IMAGE "$SERVER_IMAGE"
[[ "$TARGET_WORKLOAD" == */* && "$TARGET_WORKLOAD" != *,* ]] || {
  echo "[openssl-http] NEFI_OPENSSL_HTTP_TARGET must be one namespace/workload entry" >&2
  exit 2
}
positive_integer NEFI_OPENSSL_HTTP_OVERHEAD_DURATION_SECONDS "$OVERHEAD_DURATION_SECONDS"
positive_integer NEFI_OPENSSL_HTTP_SOAK_DURATION_SECONDS "$SOAK_DURATION_SECONDS"
[[ "$OVERHEAD_PROTOCOL" =~ ^[A-Za-z0-9_.-]+$ ]] || {
  echo "[openssl-http] NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL must be a safe label matching [A-Za-z0-9_.-]+, got: ${OVERHEAD_PROTOCOL}" >&2
  exit 2
}
[[ "$DEMO_UP_TARGET" =~ ^[A-Za-z0-9_.-]+$ && "$DEMO_DOWN_TARGET" =~ ^[A-Za-z0-9_.-]+$ ]] || {
  echo "[openssl-http] OpenSSL demo make targets must match [A-Za-z0-9_.-]+" >&2
  exit 2
}
[[ "$SMOKE_SCRIPT" == support/scripts/* && -x "$SMOKE_SCRIPT" ]] || {
  echo "[openssl-http] NEFI_OPENSSL_SMOKE_SCRIPT must be an executable support/scripts/ path: ${SMOKE_SCRIPT}" >&2
  exit 2
}
if [[ -n "$RECONNECT_TARGET" && ! "$RECONNECT_TARGET" =~ ^[A-Za-z0-9_.-]+$ ]]; then
  echo "[openssl-http] NEFI_OPENSSL_RECONNECT_TARGET must be a safe make target" >&2
  exit 2
fi

run_soak=0
if bool_enabled RUN_SOAK "$RUN_SOAK"; then
  run_soak=1
fi
expect_grpc=0
if bool_enabled NEFI_OPENSSL_HTTP_EXPECT_GRPC "$EXPECT_GRPC"; then
  expect_grpc=1
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/nefi-openssl-http.XXXXXX")"
agent_snapshot="$tmp_dir/daemonset.json"
agent_patch_file="$tmp_dir/daemonset-patch.json"
agent_effective_file="$tmp_dir/daemonset-effective.json"
agent_pods_file="$tmp_dir/agent-pods.json"
server_snapshot="$tmp_dir/deployment.json"
server_patch_file="$tmp_dir/deployment-patch.json"
baseline_log="$tmp_dir/baseline.log"
candidate_log="$tmp_dir/candidate.log"
soak_log="$tmp_dir/soak.log"
pods_before="$tmp_dir/pods-before.json"
pods_after="$tmp_dir/pods-after.json"
state_changed=0
server_state_changed=0
workloads_applied=0
cleanup_started=0
canary_node=""

run_make() {
  echo "[openssl-http] make $*"
  "$MAKE_BIN" "$@" KUBECTL="$KUBECTL" KUBE_NAMESPACE="$NEFI_NAMESPACE" DEMO_NAMESPACE="$DEMO_NAMESPACE"
}

capture_pod_snapshot() {
  "$KUBECTL" get pods -A -o json | \
    python3 support/scripts/soak-restart-check.py snapshot --namespaces ""
}

run_smoke() {
  NEFI_OPENSSL_CANARY_NODE="$canary_node" \
  NEFI_OPENSSL_HTTP_CANARY_NODE="$canary_node" \
  NEFI_OPENSSL_HTTP_CAPTURE_SIDE="$CAPTURE_SIDE" \
  NEFI_OPENSSL_HTTP_EXPECT_GRPC="$expect_grpc" \
  NEFI_OPENSSL_HTTP_OUTPUT=summary \
  NEFI_OPENSSL_REDIS_OUTPUT=summary \
  NEFI_OPENSSL_POSTGRES_OUTPUT=summary \
  NEFI_OPENSSL_MYSQL_OUTPUT=summary \
  KUBECTL="$KUBECTL" NEFI_NAMESPACE="$NEFI_NAMESPACE" DEMO_NAMESPACE="$DEMO_NAMESPACE" \
    "$SMOKE_SCRIPT"
}

render_patch() {
  local enabled="$1"
  python3 - "$agent_snapshot" "$AGENT_CONTAINER" "$AGENT_IMAGE" "$TARGET_WORKLOAD" "$enabled" >"$agent_patch_file" <<'PY'
import json
import sys

snapshot_path, container_name, image, target, enabled = sys.argv[1:]
with open(snapshot_path, "r", encoding="utf-8") as source:
    daemonset = json.load(source)
pod_spec = daemonset["spec"]["template"]["spec"]
container = next((item for item in pod_spec.get("containers", []) if item.get("name") == container_name), None)
if container is None:
    raise SystemExit(f"agent container {container_name!r} not found")
args = [
    arg for arg in container.get("args", [])
    if not arg.startswith("--enable-openssl-uprobe=")
    and not arg.startswith("--tls-uprobe-targets=")
    and not arg.startswith("--dangerously-enable-gotls-uprobe=")
]
args.extend([
    f"--enable-openssl-uprobe={'true' if enabled == '1' else 'false'}",
    f"--tls-uprobe-targets={target if enabled == '1' else ''}",
    "--dangerously-enable-gotls-uprobe=false",
])
node_selector = dict(pod_spec.get("nodeSelector") or {})
node_selector["nefi-agent"] = "enabled"
print(json.dumps({
    "spec": {
        "template": {
            "spec": {
                "nodeSelector": node_selector,
                "containers": [{
                    "name": container_name,
                    "image": image,
                    "args": args,
                }],
            },
        },
    },
}))
PY
}

render_restore_patch() {
  python3 - "$agent_snapshot" "$AGENT_CONTAINER" >"$agent_patch_file" <<'PY'
import json
import sys

snapshot_path, container_name = sys.argv[1:]
with open(snapshot_path, "r", encoding="utf-8") as source:
    daemonset = json.load(source)
pod_spec = daemonset["spec"]["template"]["spec"]
container = next((item for item in pod_spec.get("containers", []) if item.get("name") == container_name), None)
if container is None:
    raise SystemExit(f"agent container {container_name!r} not found")
restored = {
    "name": container_name,
    "image": container.get("image", ""),
    "args": container.get("args", []),
}
if "imagePullPolicy" in container:
    restored["imagePullPolicy"] = container["imagePullPolicy"]
selector = pod_spec.get("nodeSelector")
if selector is not None:
    # Strategic merge retains omitted map keys; remove the canary-only key.
    selector = {**selector, "nefi-agent": selector.get("nefi-agent")}
print(json.dumps({
    "spec": {
        "template": {
            "spec": {
                "nodeSelector": selector,
                "containers": [restored],
            },
        },
    },
}))
PY
}

verify_agent_patch() {
  "$KUBECTL" -n "$NEFI_NAMESPACE" patch daemonset "$AGENT_DAEMONSET" --type=strategic --patch-file "$agent_patch_file" --dry-run=server -o json >"$agent_effective_file"
  python3 support/scripts/canary-scope-check.py --patch "$agent_patch_file" --effective "$agent_effective_file" --container "$AGENT_CONTAINER" --node "$canary_node"
}

patch_agent() {
  local enabled="$1"
  render_patch "$enabled"
  verify_agent_patch
  state_changed=1
  "$KUBECTL" -n "$NEFI_NAMESPACE" patch daemonset "$AGENT_DAEMONSET" --type=strategic --patch-file "$agent_patch_file"
  "$KUBECTL" -n "$NEFI_NAMESPACE" rollout status "daemonset/${AGENT_DAEMONSET}" --timeout=240s
  "$KUBECTL" -n "$NEFI_NAMESPACE" get daemonset "$AGENT_DAEMONSET" -o json >"$agent_effective_file"
  "$KUBECTL" -n "$NEFI_NAMESPACE" get pods -l app=nefi-agent -o json >"$agent_pods_file"
  python3 support/scripts/canary-scope-check.py --patch "$agent_patch_file" --effective "$agent_effective_file" --container "$AGENT_CONTAINER" --node "$canary_node" --pods "$agent_pods_file"
}

restore_agent() {
  (( state_changed )) || return 0
  echo "[openssl-http] restoring original agent image, args, and node selector"
  render_restore_patch || return $?
  "$KUBECTL" -n "$NEFI_NAMESPACE" patch daemonset "$AGENT_DAEMONSET" --type=strategic --patch-file "$agent_patch_file" || return $?
  "$KUBECTL" -n "$NEFI_NAMESPACE" rollout status "daemonset/${AGENT_DAEMONSET}" --timeout=240s || return $?
  verify_restore "$agent_snapshot" "daemonset/${AGENT_DAEMONSET}" "$tmp_dir/agent-restored.json" || return $?
  state_changed=0
}

verify_restore() {
  local snapshot="$1" resource="$2" restored="$3"
  "$KUBECTL" --request-timeout=30s -n "$NEFI_NAMESPACE" get "$resource" -o json >"$restored" || return $?
  python3 support/scripts/canary-restore-check.py --snapshot "$snapshot" --restored "$restored" || return $?
}

render_server_patch() {
  local image="$1"
  python3 - "$server_snapshot" "$SERVER_CONTAINER" "$image" >"$server_patch_file" <<'PY'
import json
import sys

snapshot_path, container_name, image = sys.argv[1:]
with open(snapshot_path, "r", encoding="utf-8") as source:
    deployment = json.load(source)
containers = deployment["spec"]["template"]["spec"].get("containers", [])
if not any(item.get("name") == container_name for item in containers):
    raise SystemExit(f"server container {container_name!r} not found")
print(json.dumps({
    "spec": {
        "template": {
            "spec": {
                "containers": [{
                    "name": container_name,
                    "image": image,
                }],
            },
        },
    },
}))
PY
}

patch_server() {
  render_server_patch "$SERVER_IMAGE"
  server_state_changed=1
  "$KUBECTL" -n "$NEFI_NAMESPACE" patch deployment "$SERVER_DEPLOYMENT" --type=strategic --patch-file "$server_patch_file"
  "$KUBECTL" -n "$NEFI_NAMESPACE" rollout status "deployment/${SERVER_DEPLOYMENT}" --timeout=240s
}

restore_server() {
  (( server_state_changed )) || return 0
  echo "[openssl-http] restoring original server image"
  local original_image
  original_image="$(python3 - "$server_snapshot" "$SERVER_CONTAINER" <<'PY'
import json
import sys

snapshot_path, container_name = sys.argv[1:]
with open(snapshot_path, "r", encoding="utf-8") as source:
    deployment = json.load(source)
container = next(
    (item for item in deployment["spec"]["template"]["spec"].get("containers", []) if item.get("name") == container_name),
    None,
)
if container is None:
    raise SystemExit(f"server container {container_name!r} not found")
print(container.get("image", ""))
PY
)" || return $?
  render_server_patch "$original_image" || return $?
  "$KUBECTL" -n "$NEFI_NAMESPACE" patch deployment "$SERVER_DEPLOYMENT" --type=strategic --patch-file "$server_patch_file" || return $?
  "$KUBECTL" -n "$NEFI_NAMESPACE" rollout status "deployment/${SERVER_DEPLOYMENT}" --timeout=240s || return $?
  verify_restore "$server_snapshot" "deployment/${SERVER_DEPLOYMENT}" "$tmp_dir/server-restored.json" || return $?
  server_state_changed=0
}

delete_workloads() {
  (( workloads_applied )) || return 0
  run_make "$DEMO_DOWN_TARGET" || return $?
  workloads_applied=0
}

cleanup() {
  local rc="$?"
  local cleanup_rc=0
  local step_rc=0
  (( cleanup_started == 0 )) || exit "$rc"
  cleanup_started=1
  trap - EXIT INT TERM
  set +e
  delete_workloads
  step_rc="$?"
  (( step_rc == 0 || cleanup_rc != 0 )) || cleanup_rc="$step_rc"
  restore_agent
  step_rc="$?"
  (( step_rc == 0 || cleanup_rc != 0 )) || cleanup_rc="$step_rc"
  restore_server
  step_rc="$?"
  (( step_rc == 0 || cleanup_rc != 0 )) || cleanup_rc="$step_rc"
  if (( cleanup_rc == 0 )); then
    rm -rf "$tmp_dir"
  else
    echo "[openssl-http] cleanup failed; recovery snapshots preserved at ${tmp_dir}" >&2
  fi
  if (( rc == 0 && cleanup_rc != 0 )); then
    exit "$cleanup_rc"
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "[openssl-http] preflight: selecting exactly one nefi-agent=enabled canary node"
canary_node="$($KUBECTL get nodes -l nefi-agent=enabled -o json | python3 -c '
import json, sys
items = json.load(sys.stdin).get("items") or []
ready = []
for item in items:
    conditions = item.get("status", {}).get("conditions") or []
    if any(c.get("type") == "Ready" and c.get("status") == "True" for c in conditions):
        ready.append(item.get("metadata", {}).get("name", ""))
if len(ready) != 1:
    raise SystemExit(f"expected exactly one Ready nefi-agent=enabled node, got {ready!r}")
print(ready[0])
')"
echo "[openssl-http] canary node: ${canary_node}"

"$KUBECTL" -n "$NEFI_NAMESPACE" get daemonset "$AGENT_DAEMONSET" -o json >"$agent_snapshot"
"$KUBECTL" -n "$NEFI_NAMESPACE" get deployment "$SERVER_DEPLOYMENT" -o json >"$server_snapshot"
support/scripts/release/verify-build-source.sh "$AGENT_IMAGE"
support/scripts/release/verify-build-source.sh "$SERVER_IMAGE"

echo "[openssl-http] preflight: verifying server-rendered one-node agent patch before deployment"
render_patch 0
verify_agent_patch

echo "[openssl-http] deploying the matching server image"
patch_server

echo "[openssl-http] restricting the new agent image to the canary node with TLS disabled"
patch_agent 0
workloads_applied=1
run_make "$DEMO_UP_TARGET"

echo "[openssl-http] capturing same-image, same-node TLS-disabled baseline"
NEFI_OVERHEAD_PROTOCOL=base \
NEFI_OVERHEAD_DURATION_SECONDS="$OVERHEAD_DURATION_SECONDS" \
NEFI_OVERHEAD_OUTPUT=summary \
NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 \
NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU" \
NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$MAX_AGENT_MEMORY" \
NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$MAX_SERVER_CPU" \
NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$MAX_SERVER_MEMORY" \
KUBECTL="$KUBECTL" NEFI_NAMESPACE="$NEFI_NAMESPACE" \
  support/scripts/k8s-overhead-check.sh | tee "$baseline_log"

echo "[openssl-http] enabling OpenSSL only for ${TARGET_WORKLOAD}"
patch_agent 1

agent_pod="$($KUBECTL -n "$NEFI_NAMESPACE" get pods -l app=nefi-agent -o json | CANARY_NODE="$canary_node" python3 -c '
import json, os, sys
node = os.environ["CANARY_NODE"]
items = json.load(sys.stdin).get("items") or []
names = [item.get("metadata", {}).get("name", "") for item in items if item.get("spec", {}).get("nodeName") == node and item.get("status", {}).get("phase") == "Running"]
if len(names) != 1:
    raise SystemExit(f"expected one Running agent on {node}, got {names!r}")
print(names[0])
')"

echo "[openssl-http] waiting for OpenSSL attach on ${agent_pod}"
attached=0
for _ in $(seq 1 60); do
  logs="$($KUBECTL -n "$NEFI_NAMESPACE" logs "pod/${agent_pod}" -c "$AGENT_CONTAINER" --tail=300 2>/dev/null || true)"
  if grep -Fq "targets: ${TARGET_WORKLOAD}" <<<"$logs" && grep -Fq "[SSL] attached OpenSSL uprobe:" <<<"$logs"; then
    attached=1
    break
  fi
  sleep 2
done
if (( attached == 0 )); then
  "$KUBECTL" -n "$NEFI_NAMESPACE" logs "pod/${agent_pod}" -c "$AGENT_CONTAINER" --tail=300 >&2 || true
  echo "[openssl-http] OpenSSL attach was not observed" >&2
  exit 1
fi

if [[ -n "$RECONNECT_TARGET" ]]; then
  echo "[openssl-http] reconnecting controlled demo clients after OpenSSL attach"
  run_make "$RECONNECT_TARGET"
fi

run_smoke

echo "[openssl-http] capturing all-namespace Pod identities after controlled rollouts"
capture_pod_snapshot >"$pods_before"

echo "[openssl-http] capturing TLS-enabled candidate overhead"
NEFI_OVERHEAD_PROTOCOL="$OVERHEAD_PROTOCOL" \
NEFI_OVERHEAD_DURATION_SECONDS="$OVERHEAD_DURATION_SECONDS" \
NEFI_OVERHEAD_OUTPUT=summary \
NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 \
NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU" \
NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$MAX_AGENT_MEMORY" \
NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$MAX_SERVER_CPU" \
NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$MAX_SERVER_MEMORY" \
KUBECTL="$KUBECTL" NEFI_NAMESPACE="$NEFI_NAMESPACE" \
  support/scripts/k8s-overhead-check.sh | tee "$candidate_log"

python3 support/scripts/protocol-overhead-compare.py \
  --baseline "$baseline_log" \
  --candidate "$candidate_log" \
  --candidate-protocol "$OVERHEAD_PROTOCOL" \
  --max-agent-cpu-delta-millicores "$MAX_AGENT_CPU_DELTA" \
  --max-agent-memory-delta-mib "$MAX_AGENT_MEMORY_DELTA" \
  --max-server-cpu-delta-millicores "$MAX_SERVER_CPU_DELTA" \
  --max-server-memory-delta-mib "$MAX_SERVER_MEMORY_DELTA"

if (( run_soak )); then
  echo "[openssl-http] running ${SOAK_DURATION_SECONDS}s short soak"
  NEFI_OVERHEAD_PROTOCOL="$OVERHEAD_PROTOCOL" \
  NEFI_OVERHEAD_DURATION_SECONDS="$SOAK_DURATION_SECONDS" \
  NEFI_OVERHEAD_OUTPUT=summary \
  NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 \
  NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU" \
  NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$MAX_AGENT_MEMORY" \
  NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$MAX_SERVER_CPU" \
  NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$MAX_SERVER_MEMORY" \
  KUBECTL="$KUBECTL" NEFI_NAMESPACE="$NEFI_NAMESPACE" \
    support/scripts/k8s-overhead-check.sh | tee "$soak_log"
  run_smoke
else
  echo "[openssl-http] skipping short soak because RUN_SOAK=${RUN_SOAK}"
fi

echo "[openssl-http] verifying Pod identity and restart stability during candidate measurement"
capture_pod_snapshot >"$pods_after"
python3 support/scripts/soak-restart-check.py compare "$pods_before" "$pods_after"

echo "[openssl-http] PASS agent_image=${AGENT_IMAGE} server_image=${SERVER_IMAGE} node=${canary_node} capture_side=${CAPTURE_SIDE} expect_grpc=${expect_grpc} overhead_protocol=${OVERHEAD_PROTOCOL} target=${TARGET_WORKLOAD}"
