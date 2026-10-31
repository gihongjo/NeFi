#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
LOCAL_PORT="${NEFI_OPENSSL_POSTGRES_LOCAL_PORT:-18088}"
WAIT_SECONDS="${NEFI_OPENSSL_POSTGRES_WAIT_SECONDS:-120}"
WINDOW_SECONDS="${NEFI_OPENSSL_POSTGRES_WINDOW_SECONDS:-300}"
OUTPUT="${NEFI_OPENSSL_POSTGRES_OUTPUT:-full}"
CANARY_NODE="${NEFI_OPENSSL_CANARY_NODE:-${NEFI_OPENSSL_POSTGRES_CANARY_NODE:-}}"

validate_positive_integer() {
  local name="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]] || (( value <= 0 )); then
    echo "[openssl-postgres] ${name} must be a positive integer, got: ${value}" >&2
    exit 2
  fi
}

case "$OUTPUT" in
  full|summary) ;;
  *)
    echo "[openssl-postgres] NEFI_OPENSSL_POSTGRES_OUTPUT must be full or summary, got: ${OUTPUT}" >&2
    exit 2
    ;;
esac
validate_positive_integer NEFI_OPENSSL_POSTGRES_WAIT_SECONDS "$WAIT_SECONDS"
validate_positive_integer NEFI_OPENSSL_POSTGRES_WINDOW_SECONDS "$WINDOW_SECONDS"

pf_log="${TMPDIR:-/tmp}/nefi-openssl-postgres-port-forward.$$"
pf_pid=""

cleanup() {
  if [[ -n "$pf_pid" ]] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$pf_log"
}
trap cleanup EXIT INT TERM

echo "[openssl-postgres] checking nefi-server service in namespace ${NEFI_NAMESPACE}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null
echo "[openssl-postgres] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[openssl-postgres] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done
curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null

python3 - "$LOCAL_PORT" "$DEMO_NAMESPACE" "$WAIT_SECONDS" "$WINDOW_SECONDS" "$OUTPUT" "$CANARY_NODE" <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

port, demo_ns, wait_raw, window_raw, output, canary_node = sys.argv[1:]
wait_seconds = int(wait_raw)
window_seconds = int(window_raw)
base = f"http://127.0.0.1:{port}"
deadline = time.time() + wait_seconds
target_src = f"{demo_ns}/openssl-postgres-client"
target_dst = f"{demo_ns}/openssl-postgres-target"
control_src = f"{demo_ns}/openssl-postgres-control-client"
control_dst = f"{demo_ns}/openssl-postgres-control"
target_pod_prefix = "openssl-postgres-target-"
control_pod_prefix = "openssl-postgres-control-"
operations = {"CREATE", "INSERT", "SELECT"}
allowed_attributes = {"operation", "command", "table", "status", "truncated"}
forbidden_values = (
    "secret-token-value",
    "tenant-12345",
    "control-secret-value",
    "values (1",
    "where id = 1",
)


def fetch(path, params=None):
    query = urllib.parse.urlencode(params or {})
    suffix = f"?{query}" if query else ""
    with urllib.request.urlopen(f"{base}{path}{suffix}", timeout=5) as response:
        return json.loads(response.read().decode("utf-8"))


def protocols(edge):
    return set(edge.get("protocols") or [])


def sources(edge):
    return set(edge.get("observation_sources") or [])


def target_event(event):
    attrs = event.get("semantic_attributes") or {}
    operation = event.get("semantic_operation")
    return (
        event.get("protocol") == 13
        and event.get("namespace") == demo_ns
        and (event.get("pod_name") or "").startswith(target_pod_prefix)
        and event.get("direction") == 0
        and event.get("remote_kind") == "workload"
        and (event.get("remote_ip") or 0) > 0
        and (event.get("remote_port") or 0) > 0
        and event.get("fd", 0) > 0
        and event.get("semantic_protocol") == "postgresql"
        and operation in operations
        and (event.get("semantic_resource") or "").startswith("query:")
        and event.get("semantic_status") == "OK"
        and (event.get("semantic_status_code") or 0) == 0
        and event.get("semantic_result") == 1
        and (event.get("latency_ms") or 0) > 0
        and attrs.get("operation") == operation
        and attrs.get("command") == "QUERY"
        and attrs.get("table") == "tls_demo_items"
        and attrs.get("status") == "OK"
    )


def control_event(event):
    return (
        event.get("protocol") == 13
        and event.get("namespace") == demo_ns
        and (event.get("pod_name") or "").startswith(control_pod_prefix)
    )


def target_edge(edge):
    return (
        edge.get("source") == target_src
        and edge.get("target") == target_dst
        and "postgresql" in protocols(edge)
        and "tls" not in protocols(edge)
        and "metrics" in sources(edge)
        and bool(edge.get("has_semantic_metrics"))
        and (edge.get("semantic_count") or 0) > 0
        and (edge.get("method_count") or 0) > 0
    )


def control_edge(edge):
    return (
        edge.get("source") == control_src
        and edge.get("target") == control_dst
        and bool(edge.get("has_semantic_metrics"))
    )


def method_has_success(method):
    for item in method.get("status_counts") or []:
        try:
            status = int(item.get("status"))
            count = int(item.get("count") or 0)
        except (TypeError, ValueError):
            continue
        if status == 0 and count > 0:
            return True
    return False


def latency_matches(latency):
    if not latency or (latency.get("sample_count") or 0) <= 0 or (latency.get("avg_latency_ms") or 0) <= 0:
        return False
    for method in latency.get("methods") or []:
        attrs = method.get("attributes") or {}
        operation = method.get("method")
        if (
            method.get("protocol") == "postgresql"
            and operation in operations
            and (method.get("path") or "").startswith("query:")
            and (method.get("total") or 0) > 0
            and method_has_success(method)
            and attrs.get("operation") == operation
            and attrs.get("command") == "QUERY"
            and attrs.get("table") == "tls_demo_items"
            and attrs.get("status") == "OK"
        ):
            return True
    return False


def metadata_clean(events_response):
    body = json.dumps(events_response).lower()
    if any(value in body for value in forbidden_values):
        return False
    for event in events_response.get("events") or []:
        if "payload" in event:
            return False
        if event.get("semantic_protocol") != "postgresql":
            continue
        attrs = event.get("semantic_attributes") or {}
        if set(attrs) - allowed_attributes:
            return False
    return True


def telemetry_summary(agents_response):
    connected = []
    for agent in agents_response.get("agents") or []:
        if not agent.get("connected"):
            continue
        if canary_node and agent.get("node_name") != canary_node:
            continue
        connected.append(agent)
    submitted = sum((agent.get("telemetry") or {}).get("bpf_ssl_events_submitted") or 0 for agent in connected)
    reserve_failed = sum((agent.get("telemetry") or {}).get("bpf_ssl_ringbuf_reserve_failed") or 0 for agent in connected)
    dropped = sum((agent.get("telemetry") or {}).get("events_dropped") or 0 for agent in connected)
    return {
        "connected": len(connected),
        "submitted": submitted,
        "reserve_failed": reserve_failed,
        "events_dropped": dropped,
    }


last = {}
while time.time() < deadline:
    try:
        events_response = fetch("/api/v1/events", {"limit": 10000, "namespace": demo_ns})
        topology = fetch("/api/v1/topology", {"limit": 50000, "namespace": demo_ns, "window": window_seconds})
        agents_response = fetch("/api/v1/agents")
        events = events_response.get("events") or []
        edges = topology.get("edges") or []
        matching_events = [event for event in events if target_event(event)]
        matching_edges = [edge for edge in edges if target_edge(edge)]
        control_events = [event for event in events if control_event(event)]
        control_edges = [edge for edge in edges if control_edge(edge)]
        latency = None
        if matching_edges:
            latency = fetch(
                "/api/v1/topology/edge/latency",
                {
                    "src": matching_edges[0].get("source", ""),
                    "dst": matching_edges[0].get("target", ""),
                    "protocol": "postgresql",
                    "window": window_seconds,
                },
            )
        latency_ok = latency_matches(latency)
        telemetry = telemetry_summary(agents_response)
        server = agents_response.get("server") or {}
        last = {
            "target_event_count": len(matching_events),
            "target_edge_count": len(matching_edges),
            "control_event_count": len(control_events),
            "control_semantic_edge_count": len(control_edges),
            "metadata_clean": metadata_clean(events_response),
            "latency_ok": latency_ok,
            "telemetry": telemetry,
            "server_drops": {
                "hub_client_drops": server.get("hub_client_drops") or 0,
                "store_subscriber_drops": server.get("store_subscriber_drops") or 0,
            },
            "sample_event": matching_events[-1] if matching_events else None,
            "sample_edge": matching_edges[0] if matching_edges else None,
            "latency": latency,
        }
        passed = (
            bool(matching_events)
            and bool(matching_edges)
            and not control_events
            and not control_edges
            and last["metadata_clean"]
            and latency_ok
            and telemetry["connected"] == 1
            and telemetry["submitted"] > 0
            and telemetry["reserve_failed"] == 0
            and telemetry["events_dropped"] == 0
            and last["server_drops"]["hub_client_drops"] == 0
            and last["server_drops"]["store_subscriber_drops"] == 0
        )
        if passed:
            print("[openssl-postgres] summary")
            if output == "summary":
                last["sample_event"] = {
                    key: last["sample_event"].get(key)
                    for key in (
                        "protocol", "namespace", "pod_name", "fd", "direction", "remote_ip", "remote_port",
                        "remote_kind", "semantic_protocol", "semantic_operation", "semantic_resource",
                        "semantic_status", "semantic_status_code", "semantic_result", "semantic_attributes", "latency_ms",
                    )
                }
                if last["latency"]:
                    last["latency"] = {
                        key: last["latency"].get(key)
                        for key in ("sample_count", "avg_latency_ms", "p50_ms", "p95_ms", "p99_ms", "methods")
                    }
            print(json.dumps(last, indent=2, sort_keys=True))
            print("[openssl-postgres] PASS")
            sys.exit(0)
    except Exception as exc:
        last = {"error": str(exc)}
    time.sleep(2)

print("[openssl-postgres] FAIL", file=sys.stderr)
print(json.dumps(last, indent=2, sort_keys=True), file=sys.stderr)
sys.exit(1)
PY
