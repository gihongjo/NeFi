#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

REAL_KUBECTL="$(command -v "${KUBECTL:-kubectl}" || true)"
[[ -n "$REAL_KUBECTL" ]] || {
  echo "[ci] kubectl is required for deploy verifier tests" >&2
  exit 1
}

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

fakebin="$tmp_dir/bin"
mkdir -p "$fakebin"

cat >"$fakebin/kubectl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

mutate_render() {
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
      sed '/enable_kafka_semantic:/d'
      ;;
    missing-protocol-semantic-arg)
      sed '/--enable-kafka-semantic=$(NEFI_ENABLE_KAFKA_SEMANTIC)/d'
      ;;
    invalid-protocol-semantic-bool)
      sed 's/enable_kafka_semantic: "false"/enable_kafka_semantic: "maybe"/g'
      ;;
    invalid-sender-queue-size)
      sed 's/sender_queue_size: "512"/sender_queue_size: "0"/g'
      ;;
    openssl-enabled)
      sed 's/--enable-openssl-uprobe=false/--enable-openssl-uprobe=true/g'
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
    scripts/ci/verify-deploy.sh >"$out" 2>&1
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

target_body() {
  local target="$1"
  awk -v target="$target" '
    $0 == target ":" { in_target=1; next }
    in_target && /^[A-Za-z0-9_.-]+:/ { in_target=0 }
    in_target { print }
  ' Makefile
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

echo "[ci] deploy-image targets preserve current canary/prod scope"
reject_target_text agent-deploy-image "apply -f deploy/agent-daemonset.yaml"
reject_target_text agent-deploy-image "apply -k deploy/overlays"
require_target_text agent-deploy-image "get daemonset/nefi-agent"
require_target_text agent-deploy-image "set image daemonset/nefi-agent"
reject_target_text server-deploy-image "apply -f deploy/server-deployment.yaml"
reject_target_text server-deploy-image "apply -k deploy/overlays"
require_target_text server-deploy-image "get deployment/nefi-server"
require_target_text server-deploy-image "set image deployment/nefi-server"

echo "[ci] deploy verifier rejects system/CNI gRPC target"
expect_failure "grpc-system-target" "grpc_uprobe_targets must not target system/CNI namespace"

echo "[ci] deploy verifier rejects malformed gRPC target"
expect_failure "grpc-malformed-target" "grpc_uprobe_targets entries must be namespace/workload"

echo "[ci] deploy verifier rejects missing system namespace exclusion"
expect_failure "missing-exclude-namespace" "missing excluded namespace: kube-system"

echo "[ci] deploy verifier rejects narrowed MVP trace scope"
expect_failure "trace-scope-namespaces" "trace_scope must remain all-app-namespaces"

echo "[ci] deploy verifier rejects missing agent tuning settings"
expect_failure "missing-agent-tuning" "missing agent gRPC uprobe scan interval setting"

echo "[ci] deploy verifier rejects missing protocol semantic setting"
expect_failure "missing-protocol-semantic-setting" "missing agent Kafka semantic enable setting"

echo "[ci] deploy verifier rejects missing protocol semantic arg"
expect_failure "missing-protocol-semantic-arg" "missing agent Kafka semantic enable arg"

echo "[ci] deploy verifier rejects invalid protocol semantic bool"
expect_failure "invalid-protocol-semantic-bool" "enable_kafka_semantic must be true or false"

echo "[ci] deploy verifier rejects invalid sender queue size"
expect_failure "invalid-sender-queue-size" "sender_queue_size must be a positive integer"

echo "[ci] deploy verifier rejects enabled OpenSSL uprobe"
expect_failure "openssl-enabled" "missing agent OpenSSL uprobe disabled arg"

echo "[ci] deploy verifier rejects raw payload forwarding"
expect_failure "send-payload-enabled" "unexpected agent raw payload forwarding arg"

echo "[ci] deploy verifier rejects invalid server capacity"
expect_failure "server-capacity-zero" "store_capacity must be a positive integer"

echo "[ci] deploy verifier rejects missing server connection hint TTL arg"
expect_failure "server-missing-conn-ttl-arg" "missing server connection hint TTL arg"

echo "[ci] deploy verifier rejects missing collector service split"
expect_failure "collector-missing-service" "missing nefi-collector gRPC collector service"

echo "[ci] deploy verifier rejects agent connection to HTTP/UI service"
expect_failure "agent-collector-addr-old" "missing agent collector service address"

echo "[ci] deploy verifier rejects direct NodePort exposure"
expect_failure "server-nodeport" "unexpected public NodePort service exposure"

echo "[ci] deploy verifier rejects demo unpinned image tags"
demo_latest_manifest="$tmp_dir/demo-unpinned.yaml"
sed 's|ghcr.io/bojand/ghz@sha256:[0-9a-f]*|ghcr.io/bojand/ghz:latest|' \
  deploy/demo-workloads.yaml >"$demo_latest_manifest"
if DEMO_WORKLOADS_FILE="$demo_latest_manifest" run_verify "" "$tmp_dir/demo-unpinned.out"; then
  echo "[ci] expected deploy verifier to reject demo unpinned image tag" >&2
  exit 1
fi
grep -Fq "demo workloads images must be digest-pinned" "$tmp_dir/demo-unpinned.out"
grep -Fq "ghcr.io/bojand/ghz:latest" "$tmp_dir/demo-unpinned.out"

echo "[ci] deploy verifier rejects owner demo unpinned image tags"
owner_demo_latest_manifest="$tmp_dir/owner-demo-unpinned.yaml"
sed 's|docker.io/curlimages/curl@sha256:[0-9a-f]*|docker.io/curlimages/curl:latest|' \
  deploy/demo-owner-workloads.yaml >"$owner_demo_latest_manifest"
if OWNER_DEMO_WORKLOADS_FILE="$owner_demo_latest_manifest" run_verify "" "$tmp_dir/owner-demo-unpinned.out"; then
  echo "[ci] expected deploy verifier to reject owner demo unpinned image tag" >&2
  exit 1
fi
grep -Fq "owner demo workloads images must be digest-pinned" "$tmp_dir/owner-demo-unpinned.out"
grep -Fq "docker.io/curlimages/curl:latest" "$tmp_dir/owner-demo-unpinned.out"

echo "[ci] deploy verifier policy tests PASS"
