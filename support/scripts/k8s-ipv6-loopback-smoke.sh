#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
LOCAL_PORT="${NEFI_IPV6_SMOKE_LOCAL_PORT:-18092}"
WAIT_SECONDS="${NEFI_IPV6_SMOKE_WAIT_SECONDS:-120}"
MANIFEST="${NEFI_IPV6_SMOKE_MANIFEST:-support/deploy/demo-ipv6-loopback-workload.yaml}"

if [[ ! "$WAIT_SECONDS" =~ ^[1-9][0-9]*$ ]]; then
  echo "[ipv6-smoke] NEFI_IPV6_SMOKE_WAIT_SECONDS must be a positive integer, got: ${WAIT_SECONDS}" >&2
  exit 2
fi

if [[ ! -f "$MANIFEST" ]]; then
  echo "[ipv6-smoke] manifest not found: ${MANIFEST}" >&2
  exit 2
fi

pf_log="${TMPDIR:-/tmp}/nefi-ipv6-smoke-port-forward.$$"
pf_pid=""
workload_applied=0

cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  set +e
  if [[ -n "$pf_pid" ]] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1
    wait "$pf_pid" >/dev/null 2>&1
  fi
  rm -f "$pf_log"
  if [[ "$workload_applied" == "1" ]]; then
    "$KUBECTL" -n "$DEMO_NAMESPACE" delete -f "$MANIFEST" \
      --ignore-not-found --wait=true >/dev/null
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

echo "[ipv6-smoke] checking one-node canary scope"
canary_nodes="$($KUBECTL get nodes -l nefi-agent=enabled -o name)"
canary_node_count="$(grep -c . <<<"$canary_nodes" || true)"
if [[ "$canary_node_count" != "1" ]]; then
  echo "[ipv6-smoke] expected exactly one nefi-agent=enabled node, got: ${canary_node_count}" >&2
  exit 1
fi
canary_node="${canary_nodes#node/}"

agent_nodes="$($KUBECTL -n "$NEFI_NAMESPACE" get pods -l app=nefi-agent \
  --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}')"
if ! grep -Fxq "$canary_node" <<<"$agent_nodes"; then
  echo "[ipv6-smoke] no running nefi-agent on canary node ${canary_node}" >&2
  exit 1
fi

"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null
if "$KUBECTL" -n "$DEMO_NAMESPACE" get deployment dualstack-ipv6-smoke >/dev/null 2>&1; then
  echo "[ipv6-smoke] deployment ${DEMO_NAMESPACE}/dualstack-ipv6-smoke already exists; refusing to take ownership" >&2
  exit 1
fi

echo "[ipv6-smoke] applying temporary workload on ${canary_node}"
"$KUBECTL" -n "$DEMO_NAMESPACE" apply -f "$MANIFEST" >/dev/null
workload_applied=1
"$KUBECTL" -n "$DEMO_NAMESPACE" rollout status deployment/dualstack-ipv6-smoke --timeout=180s
workload_pod="$($KUBECTL -n "$DEMO_NAMESPACE" get pods \
  -l app=dualstack-ipv6-smoke \
  -o jsonpath='{.items[0].metadata.name}')"
if [[ -z "$workload_pod" ]]; then
  echo "[ipv6-smoke] workload Pod was not found after rollout" >&2
  exit 1
fi

deadline=$((SECONDS + WAIT_SECONDS))
while (( SECONDS < deadline )); do
  if "$KUBECTL" -n "$DEMO_NAMESPACE" logs deployment/dualstack-ipv6-smoke \
    -c client --tail=20 2>/dev/null | grep -Fq ipv6-http-ok; then
    break
  fi
  sleep 2
done
if ! "$KUBECTL" -n "$DEMO_NAMESPACE" logs deployment/dualstack-ipv6-smoke \
  -c client --tail=20 2>/dev/null | grep -Fq ipv6-http-ok; then
  echo "[ipv6-smoke] workload did not confirm HTTP over ::1" >&2
  exit 1
fi

echo "[ipv6-smoke] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server \
  "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[ipv6-smoke] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done
curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null

python3 - "$LOCAL_PORT" "$DEMO_NAMESPACE" "$WAIT_SECONDS" "$workload_pod" <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

port = sys.argv[1]
namespace = sys.argv[2]
wait_seconds = int(sys.argv[3])
workload_pod = sys.argv[4]
base = f"http://127.0.0.1:{port}"
deadline = time.time() + wait_seconds
event_matches = []
edge_matches = []


def fetch(path, params):
    query = urllib.parse.urlencode(params)
    with urllib.request.urlopen(f"{base}{path}?{query}", timeout=5) as response:
        return json.load(response)


while time.time() < deadline:
    events = fetch(
        "/api/v1/events",
        {"limit": 10000, "namespace": namespace},
    ).get("events") or []
    event_matches = [
        event
        for event in events
        if event.get("pod_name") == workload_pod
        and event.get("remote_addr") == "::1"
        and int(event.get("remote_ip") or 0) == 0
        and event.get("http_method") == "GET"
        and event.get("http_path") == "/echo"
        and int(event.get("http_status") or 0) == 200
        and float(event.get("latency_ms") or 0) > 0
        and "payload" not in event
    ]

    edges = fetch(
        "/api/v1/topology",
        {"limit": 50000, "namespace": namespace, "window": 120},
    ).get("edges") or []
    edge_matches = [
        edge
        for edge in edges
        if "dualstack-ipv6-smoke" in (edge.get("source") or "")
        and edge.get("target") == "::1"
        and edge.get("target_type") == "loopback"
        and "http" in (edge.get("protocols") or [])
        and int(edge.get("semantic_count") or 0) > 0
        and int(edge.get("total") or 0) > 0
    ]
    if event_matches and edge_matches:
        break
    time.sleep(2)

if not event_matches or not edge_matches:
    raise SystemExit(
        "[ipv6-smoke] native IPv6 path missing: "
        f"event_matches={len(event_matches)} edge_matches={len(edge_matches)}"
    )

print("[ipv6-smoke] PASS")
print(json.dumps({
    "events": len(event_matches),
    "edges": len(edge_matches),
    "remote_addr": "::1",
    "legacy_remote_ip": 0,
    "target_type": "loopback",
}, indent=2, sort_keys=True))
PY
