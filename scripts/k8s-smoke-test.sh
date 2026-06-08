#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
LOCAL_PORT="${NEFI_SMOKE_LOCAL_PORT:-18080}"
WAIT_SECONDS="${NEFI_SMOKE_WAIT_SECONDS:-120}"

pf_log="${TMPDIR:-/tmp}/nefi-port-forward.$$"
pf_pid=""

cleanup() {
  if [ -n "$pf_pid" ] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$pf_log"
}
trap cleanup EXIT INT TERM

echo "[smoke] checking nefi-server service in namespace ${NEFI_NAMESPACE}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null

echo "[smoke] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[smoke] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null

python3 - "$LOCAL_PORT" "$DEMO_NAMESPACE" "$WAIT_SECONDS" <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

port = sys.argv[1]
demo_ns = sys.argv[2]
wait_seconds = int(sys.argv[3])
base = f"http://127.0.0.1:{port}"
deadline = time.time() + wait_seconds


def fetch(path, params):
    query = urllib.parse.urlencode(params)
    with urllib.request.urlopen(f"{base}{path}?{query}", timeout=5) as res:
        return json.loads(res.read().decode("utf-8"))


def is_http_edge(edge):
    src = edge.get("source", "")
    dst = edge.get("target", "")
    total = edge.get("total") or 0
    return total > 0 and "http-trafficgen" in src and (
        "catalog" in dst or "payments" in dst
    )


def is_grpc_event(event):
    path = event.get("grpc_path") or ""
    stream_id = event.get("grpc_stream_id") or 0
    return stream_id > 0 and (
        path == "/grpcbin.GRPCBin/Empty" or "grpcbin.GRPCBin" in path
    )


def is_grpc_edge(edge):
    src = edge.get("source", "")
    dst = edge.get("target", "")
    total = edge.get("total") or 0
    return total > 0 and "grpc-trafficgen" in src and "grpcbin" in dst


def is_redis_hint(edge):
    src = edge.get("source", "")
    dst = edge.get("target", "")
    total = edge.get("total") or 0
    return total == 0 and (
        "redis-trafficgen" in src or "redis-monitor" in src
    ) and "redis" in dst


last = {}
while time.time() < deadline:
    events_resp = fetch("/api/v1/events", {"limit": 10000, "namespace": demo_ns})
    topo_resp = fetch(
        "/api/v1/topology",
        {"limit": 50000, "namespace": demo_ns, "window": 300},
    )
    events = events_resp.get("events") or []
    edges = topo_resp.get("edges") or []

    http_edges = [edge for edge in edges if is_http_edge(edge)]
    grpc_events = [event for event in events if is_grpc_event(event)]
    grpc_edges = [edge for edge in edges if is_grpc_edge(edge)]
    redis_hints = [edge for edge in edges if is_redis_hint(edge)]

    last = {
        "event_count": len(events),
        "node_count": len(topo_resp.get("nodes") or []),
        "edge_count": len(edges),
        "http_edges": http_edges[:5],
        "grpc_events": grpc_events[:5],
        "grpc_edges": grpc_edges[:5],
        "redis_hints": redis_hints[:5],
        "sample_edges": edges[:10],
        "sample_grpc_paths": [
            event.get("grpc_path") for event in events if event.get("grpc_path")
        ][:10],
    }

    if http_edges and grpc_events and grpc_edges and redis_hints:
        print("[smoke] PASS")
        print(json.dumps(last, indent=2, sort_keys=True))
        sys.exit(0)

    time.sleep(5)

print("[smoke] FAIL: expected HTTP edge, gRPC semantic event, gRPC counted edge, and Redis TCP hint")
print(json.dumps(last, indent=2, sort_keys=True))
sys.exit(1)
PY
