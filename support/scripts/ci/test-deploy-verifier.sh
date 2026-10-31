#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

REAL_KUBECTL="$(command -v "${KUBECTL:-kubectl}" || true)"
[[ -n "$REAL_KUBECTL" ]] || {
  echo "[ci] kubectl is required for deploy verifier tests" >&2
  exit 1
}

tmp_dir="$(mktemp -d "${ROOT_DIR}/source/.tmp-deploy-verifier.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

fakebin="$tmp_dir/bin"
mkdir -p "$fakebin"

cat >"$fakebin/kubectl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

mutate_render() {
  local semantic_protocol="${NEFI_DEPLOY_VERIFY_PROTOCOL:-kafka}"
  local semantic_protocol_upper
  semantic_protocol_upper="$(printf '%s' "$semantic_protocol" | tr '[:lower:]' '[:upper:]')"

  case "${NEFI_DEPLOY_VERIFY_MUTATION:-}" in
    "")
      cat
      ;;
    grpc-system-target)
      sed 's/grpc_uprobe_targets: ""/grpc_uprobe_targets: kube-system\/coredns/g'
      ;;
    grpc-malformed-target)
      sed 's/grpc_uprobe_targets: ""/grpc_uprobe_targets: grpcbin/g'
      ;;
    missing-exclude-namespace)
      sed 's/exclude_namespaces: kube-system,kube-public,kube-node-lease,nefi,calico-system,tigera-operator/exclude_namespaces: kube-public,kube-node-lease,nefi,calico-system,tigera-operator/g'
      ;;
    trace-scope-namespaces)
      sed 's/trace_scope: all-app-namespaces/trace_scope: namespaces/g'
      ;;
    missing-agent-tuning)
      sed '/grpc_uprobe_scan_interval:/d'
      ;;
    missing-protocol-semantic-setting)
      sed "/enable_${semantic_protocol}_semantic:/d"
      ;;
    missing-protocol-semantic-arg)
      sed "/--enable-${semantic_protocol}-semantic=\$(NEFI_ENABLE_${semantic_protocol_upper}_SEMANTIC)/d"
      ;;
    invalid-protocol-semantic-bool)
      sed "s/enable_${semantic_protocol}_semantic: \"false\"/enable_${semantic_protocol}_semantic: \"maybe\"/g"
      ;;
    invalid-sender-queue-size)
      sed 's/sender_queue_size: "512"/sender_queue_size: "0"/g'
      ;;
    invalid-go-memory-limit-percent)
      sed 's/go_memory_limit_percent: "70"/go_memory_limit_percent: "91"/g'
      ;;
    openssl-enabled)
      sed 's/--enable-openssl-uprobe=false/--enable-openssl-uprobe=true/g'
      ;;
    missing-tls-target-arg)
      sed '/--tls-uprobe-targets=/d'
      ;;
    send-payload-enabled)
      sed '/--log-payload=false/a\
            - --send-payload=true'
      ;;
    server-capacity-zero)
      sed 's/store_capacity: "10000"/store_capacity: "0"/g'
      ;;
    server-missing-conn-ttl-arg)
      sed '/--conn-hint-ttl=$(NEFI_CONN_HINT_TTL)/d'
      ;;
    server-websocket-negative)
      sed 's/websocket_max_clients: "0"/websocket_max_clients: "-1"/g'
      ;;
    server-missing-websocket-arg)
      sed '/--websocket-max-clients=$(NEFI_WEBSOCKET_MAX_CLIENTS)/d'
      ;;
    collector-missing-service)
      sed 's/name: nefi-collector/name: nefi-collector-renamed/g'
      ;;
    agent-collector-addr-old)
      sed 's/nefi-collector.nefi.svc.cluster.local:9090/nefi-server.nefi.svc.cluster.local:9090/g'
      ;;
    server-nodeport)
      sed 's/type: ClusterIP/type: NodePort/g'
      ;;
    *)
      echo "fake kubectl: unknown mutation: ${NEFI_DEPLOY_VERIFY_MUTATION}" >&2
      exit 2
      ;;
  esac
}

case "$1" in
  kustomize)
    "$REAL_KUBECTL" "$@" | mutate_render
    ;;
  apply)
    exit 0
    ;;
  *)
    echo "fake kubectl: unsupported command: $*" >&2
    exit 1
    ;;
esac
SH
chmod +x "$fakebin/kubectl"

run_verify() {
  local mutation="$1"
  local out="$2"
  NEFI_DEPLOY_VERIFY_MUTATION="$mutation" \
    PATH="$fakebin:$PATH" \
    KUBECTL=kubectl \
    REAL_KUBECTL="$REAL_KUBECTL" \
    support/scripts/ci/verify-deploy.sh >"$out" 2>&1
}

expect_failure() {
  local mutation="$1"
  local expected="$2"
  local out="$tmp_dir/${mutation}.out"

  if run_verify "$mutation" "$out"; then
    echo "[ci] expected deploy verifier to reject mutation: ${mutation}" >&2
    exit 1
  fi
  grep -Fq "$expected" "$out"
}

expect_protocol_failure() {
  local protocol="$1"
  local mutation="$2"
  local expected="$3"
  local out="$tmp_dir/${mutation}-${protocol}.out"

  if NEFI_DEPLOY_VERIFY_PROTOCOL="$protocol" run_verify "$mutation" "$out"; then
    echo "[ci] expected deploy verifier to reject mutation: ${mutation} (${protocol})" >&2
    exit 1
  fi
  grep -Fq "$expected" "$out"
}

protocol_display_name() {
  case "$1" in
    sql) echo "SQL" ;;
    kafka) echo "Kafka" ;;
    amqp) echo "AMQP" ;;
    nats) echo "NATS" ;;
    mongo) echo "Mongo" ;;
    cassandra) echo "Cassandra" ;;
    *)
      echo "[ci] unknown protocol display name: $1" >&2
      exit 1
      ;;
  esac
}

target_body() {
  local target="$1"
  awk -v target="$target" '
    $0 == target ":" { in_target=1; next }
    in_target && /^[A-Za-z0-9_.-]+:/ { in_target=0 }
    in_target { print }
  ' support/Makefile
}

reject_target_text() {
  local target="$1"
  local unexpected="$2"

  if target_body "$target" | grep -Fq "$unexpected"; then
    echo "[ci] ${target} must not contain: ${unexpected}" >&2
    exit 1
  fi
}

require_target_text() {
  local target="$1"
  local expected="$2"

  if ! target_body "$target" | grep -Fq "$expected"; then
    echo "[ci] ${target} must contain: ${expected}" >&2
    exit 1
  fi
}

echo "[ci] deploy verifier accepts current manifests"
run_verify "" "$tmp_dir/pass.out"
grep -Fq "deploy manifests are reproducible" "$tmp_dir/pass.out"

echo "[ci] deploy verifier defaults match agent policy"
cat >"$tmp_dir/policy-defaults.go" <<'GO'
package main

import (
	"encoding/json"
	"fmt"

	agentpolicy "github.com/gihongjo/nefi/internal/agent/policy"
)

func main() {
	payload, err := json.Marshal(map[string][]string{
		"exclude_namespaces": agentpolicy.DefaultExcludeNamespaces(),
		"deny_processes":     agentpolicy.DefaultDenyProcesses(),
	})
	if err != nil {
		panic(err)
	}
	fmt.Println(string(payload))
}
GO
POLICY_DEFAULTS="$(go run "$tmp_dir/policy-defaults.go")" python3 - <<'PY'
import json
import os
import re
from pathlib import Path

defaults = json.loads(os.environ["POLICY_DEFAULTS"])

def csv_value(path, key):
    text = Path(path).read_text(encoding="utf-8")
    match = re.search(rf"^\s*{re.escape(key)}:\s*(.+?)\s*$", text, re.MULTILINE)
    if not match:
        raise SystemExit(f"{path}: missing {key}")
    return [part.strip().strip('"') for part in match.group(1).split(",") if part.strip()]

for path in (
    "support/deploy/base/agent-daemonset.yaml",
    "support/deploy/agent-daemonset.yaml",
    "support/deploy/overlays/canary/agent-config-patch.yaml",
    "support/deploy/overlays/prod/agent-config-patch.yaml",
):
    for key, want in defaults.items():
        got = csv_value(path, key)
        if got != want:
            raise SystemExit(f"{path}: {key} = {got}, want {want}")

verify = Path("support/scripts/ci/verify-deploy.sh").read_text(encoding="utf-8")
namespace_loop = re.search(r"for namespace in ([^;]+); do\s+require_csv_value \"\$exclude_namespaces\"", verify)
if not namespace_loop:
    raise SystemExit("verify-deploy.sh: missing excluded namespace guard loop")
got_namespaces = namespace_loop.group(1).split()
if got_namespaces != defaults["exclude_namespaces"]:
    raise SystemExit(f"verify-deploy.sh excluded namespaces = {got_namespaces}, want {defaults['exclude_namespaces']}")

deny_loop = re.search(r"for process in ([^;]+); do\s+require_csv_value \"\$deny_processes\"", verify)
if not deny_loop:
    raise SystemExit("verify-deploy.sh: missing denied process guard loop")
got_processes = [item.replace("\\*", "*") for item in deny_loop.group(1).split()]
if got_processes != defaults["deny_processes"]:
    raise SystemExit(f"verify-deploy.sh denied processes = {got_processes}, want {defaults['deny_processes']}")

system_block = re.search(r"local system_namespaces=\(\s*(.*?)\s*\)", verify, re.S)
if not system_block:
    raise SystemExit("verify-deploy.sh: missing system namespace gRPC target guard")
got_system_namespaces = system_block.group(1).split()
if got_system_namespaces != defaults["exclude_namespaces"]:
    raise SystemExit(f"verify-deploy.sh gRPC system namespaces = {got_system_namespaces}, want {defaults['exclude_namespaces']}")
PY

echo "[ci] deploy-image targets preserve current canary/prod scope"
reject_target_text agent-deploy-image "apply -f support/deploy/agent-daemonset.yaml"
reject_target_text agent-deploy-image "apply -k support/deploy/overlays"
require_target_text agent-deploy-image "get daemonset/nefi-agent"
require_target_text agent-deploy-image "set image daemonset/nefi-agent"
reject_target_text server-deploy-image "apply -f support/deploy/server-deployment.yaml"
reject_target_text server-deploy-image "apply -k support/deploy/overlays"
require_target_text server-deploy-image "get deployment/nefi-server"
require_target_text server-deploy-image "set image deployment/nefi-server"

echo "[ci] deploy verifier rejects system/CNI gRPC target"
expect_failure "grpc-system-target" "grpc_uprobe_targets must not target system/CNI namespace"

echo "[ci] deploy verifier rejects malformed gRPC target"
expect_failure "grpc-malformed-target" "grpc_uprobe_targets entries must be namespace/workload"

echo "[ci] deploy verifier requires fail-closed TLS target arg"
expect_failure "missing-tls-target-arg" "missing agent TLS uprobe fail-closed target arg"

echo "[ci] deploy verifier rejects missing system namespace exclusion"
expect_failure "missing-exclude-namespace" "missing excluded namespace: kube-system"

echo "[ci] deploy verifier rejects narrowed MVP trace scope"
expect_failure "trace-scope-namespaces" "trace_scope must remain all-app-namespaces"

echo "[ci] deploy verifier rejects missing agent tuning settings"
expect_failure "missing-agent-tuning" "missing agent gRPC uprobe scan interval setting"

echo "[ci] deploy verifier rejects missing protocol semantic settings"
for protocol in sql kafka amqp nats mongo cassandra; do
  display="$(protocol_display_name "$protocol")"
  expect_protocol_failure "$protocol" "missing-protocol-semantic-setting" "missing agent ${display} semantic enable setting"
done

echo "[ci] deploy verifier rejects missing protocol semantic args"
for protocol in sql kafka amqp nats mongo cassandra; do
  display="$(protocol_display_name "$protocol")"
  expect_protocol_failure "$protocol" "missing-protocol-semantic-arg" "missing agent ${display} semantic enable arg"
done

echo "[ci] deploy verifier rejects invalid protocol semantic bools"
for protocol in sql kafka amqp nats mongo cassandra; do
  expect_protocol_failure "$protocol" "invalid-protocol-semantic-bool" "enable_${protocol}_semantic must be true or false"
done

echo "[ci] deploy verifier rejects invalid sender queue size"
expect_failure "invalid-sender-queue-size" "sender_queue_size must be a positive integer"

echo "[ci] deploy verifier rejects invalid Go memory limit percent"
expect_failure "invalid-go-memory-limit-percent" "go_memory_limit_percent must be an integer between 0 and 90"

echo "[ci] deploy verifier rejects enabled OpenSSL uprobe"
expect_failure "openssl-enabled" "missing agent OpenSSL uprobe disabled arg"

echo "[ci] deploy verifier rejects raw payload forwarding"
expect_failure "send-payload-enabled" "unexpected agent raw payload forwarding arg"

echo "[ci] deploy verifier rejects invalid server capacity"
expect_failure "server-capacity-zero" "store_capacity must be a positive integer"

echo "[ci] deploy verifier rejects missing server connection hint TTL arg"
expect_failure "server-missing-conn-ttl-arg" "missing server connection hint TTL arg"

echo "[ci] deploy verifier rejects invalid server WebSocket client limit"
expect_failure "server-websocket-negative" "websocket_max_clients must be a non-negative integer"

echo "[ci] deploy verifier rejects missing server WebSocket client limit arg"
expect_failure "server-missing-websocket-arg" "missing server WebSocket max clients arg"

echo "[ci] deploy verifier rejects missing collector service split"
expect_failure "collector-missing-service" "missing nefi-collector gRPC collector service"

echo "[ci] deploy verifier rejects agent connection to HTTP/UI service"
expect_failure "agent-collector-addr-old" "missing agent collector service address"

echo "[ci] deploy verifier rejects direct NodePort exposure"
expect_failure "server-nodeport" "unexpected public NodePort service exposure"

echo "[ci] deploy verifier rejects demo unpinned image tags"
demo_latest_manifest="$tmp_dir/demo-unpinned.yaml"
sed 's|ghcr.io/bojand/ghz@sha256:[0-9a-f]*|ghcr.io/bojand/ghz:latest|' \
  support/deploy/demo-workloads.yaml >"$demo_latest_manifest"
if DEMO_WORKLOADS_FILE="$demo_latest_manifest" run_verify "" "$tmp_dir/demo-unpinned.out"; then
  echo "[ci] expected deploy verifier to reject demo unpinned image tag" >&2
  exit 1
fi
grep -Fq "demo workloads images must be digest-pinned" "$tmp_dir/demo-unpinned.out"
grep -Fq "ghcr.io/bojand/ghz:latest" "$tmp_dir/demo-unpinned.out"

echo "[ci] deploy verifier rejects owner demo unpinned image tags"
owner_demo_latest_manifest="$tmp_dir/owner-demo-unpinned.yaml"
sed 's|docker.io/curlimages/curl@sha256:[0-9a-f]*|docker.io/curlimages/curl:latest|' \
  support/deploy/demo-owner-workloads.yaml >"$owner_demo_latest_manifest"
if OWNER_DEMO_WORKLOADS_FILE="$owner_demo_latest_manifest" run_verify "" "$tmp_dir/owner-demo-unpinned.out"; then
  echo "[ci] expected deploy verifier to reject owner demo unpinned image tag" >&2
  exit 1
fi
grep -Fq "owner demo workloads images must be digest-pinned" "$tmp_dir/owner-demo-unpinned.out"
grep -Fq "docker.io/curlimages/curl:latest" "$tmp_dir/owner-demo-unpinned.out"

echo "[ci] deploy verifier policy tests PASS"
