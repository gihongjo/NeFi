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
    openssl-enabled)
      sed 's/--enable-openssl-uprobe=false/--enable-openssl-uprobe=true/g'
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

echo "[ci] deploy verifier accepts current manifests"
run_verify "" "$tmp_dir/pass.out"
grep -Fq "deploy manifests are reproducible" "$tmp_dir/pass.out"

echo "[ci] deploy verifier rejects system/CNI gRPC target"
expect_failure "grpc-system-target" "grpc_uprobe_targets must not target system/CNI namespace"

echo "[ci] deploy verifier rejects malformed gRPC target"
expect_failure "grpc-malformed-target" "grpc_uprobe_targets entries must be namespace/workload"

echo "[ci] deploy verifier rejects missing system namespace exclusion"
expect_failure "missing-exclude-namespace" "missing excluded namespace: kube-system"

echo "[ci] deploy verifier rejects narrowed MVP trace scope"
expect_failure "trace-scope-namespaces" "trace_scope must remain all-app-namespaces"

echo "[ci] deploy verifier rejects enabled OpenSSL uprobe"
expect_failure "openssl-enabled" "missing agent OpenSSL uprobe disabled arg"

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

echo "[ci] deploy verifier policy tests PASS"
