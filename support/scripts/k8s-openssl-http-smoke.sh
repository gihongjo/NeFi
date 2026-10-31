#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
LOCAL_PORT="${NEFI_OPENSSL_HTTP_LOCAL_PORT:-18086}"
WAIT_SECONDS="${NEFI_OPENSSL_HTTP_WAIT_SECONDS:-120}"
WINDOW_SECONDS="${NEFI_OPENSSL_HTTP_WINDOW_SECONDS:-300}"
OUTPUT="${NEFI_OPENSSL_HTTP_OUTPUT:-full}"
CANARY_NODE="${NEFI_OPENSSL_HTTP_CANARY_NODE:-}"
CAPTURE_SIDE="${NEFI_OPENSSL_HTTP_CAPTURE_SIDE:-server}"
EXPECT_GRPC_RAW="${NEFI_OPENSSL_HTTP_EXPECT_GRPC:-0}"

validate_positive_integer() {
  local name="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]] || (( value <= 0 )); then
    echo "[openssl-http] ${name} must be a positive integer, got: ${value}" >&2
    exit 2
  fi
}

case "$OUTPUT" in
  full|summary) ;;
  *)
    echo "[openssl-http] NEFI_OPENSSL_HTTP_OUTPUT must be full or summary, got: ${OUTPUT}" >&2
    exit 2
    ;;
esac
case "$CAPTURE_SIDE" in
  server|client) ;;
  *)
    echo "[openssl-http] NEFI_OPENSSL_HTTP_CAPTURE_SIDE must be server or client, got: ${CAPTURE_SIDE}" >&2
    exit 2
    ;;
esac
case "${EXPECT_GRPC_RAW,,}" in
  1|true|yes|on) EXPECT_GRPC=1 ;;
  0|false|no|off) EXPECT_GRPC=0 ;;
  *)
    echo "[openssl-http] NEFI_OPENSSL_HTTP_EXPECT_GRPC must be 0/1 or true/false, got: ${EXPECT_GRPC_RAW}" >&2
    exit 2
    ;;
esac
validate_positive_integer NEFI_OPENSSL_HTTP_WAIT_SECONDS "$WAIT_SECONDS"
validate_positive_integer NEFI_OPENSSL_HTTP_WINDOW_SECONDS "$WINDOW_SECONDS"

pf_log="${TMPDIR:-/tmp}/nefi-openssl-http-port-forward.$$"
pf_pid=""

cleanup() {
  if [[ -n "$pf_pid" ]] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$pf_log"
}
trap cleanup EXIT INT TERM

echo "[openssl-http] checking nefi-server service in namespace ${NEFI_NAMESPACE}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null
echo "[openssl-http] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[openssl-http] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done
curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null

python3 - "$LOCAL_PORT" "$DEMO_NAMESPACE" "$WAIT_SECONDS" "$WINDOW_SECONDS" "$OUTPUT" "$CANARY_NODE" "$CAPTURE_SIDE" "$EXPECT_GRPC" <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

port, demo_ns, wait_raw, window_raw, output, canary_node, capture_side, expect_grpc_raw = sys.argv[1:]
wait_seconds = int(wait_raw)
window_seconds = int(window_raw)
expect_grpc = expect_grpc_raw == "1"
base = f"http://127.0.0.1:{port}"
deadline = time.time() + wait_seconds
target_src = f"{demo_ns}/openssl-http-client"
target_dst = f"{demo_ns}/openssl-http-target" if capture_side == "server" else f"service/{demo_ns}/openssl-http-target"
control_src = f"{demo_ns}/openssl-http-control-client"
control_dst = f"{demo_ns}/openssl-http-control"
target_event_pod_prefix = f"openssl-http-{'target' if capture_side == 'server' else 'client'}-"
control_event_pod_prefix = f"openssl-http-{'control' if capture_side == 'server' else 'control-client'}-"
expected_direction = 0 if capture_side == "server" else 1
expected_remote_kind = "workload" if capture_side == "server" else "service"
expected_remote_port = None if capture_side == "server" else 8443


def fetch(path, params=None):
    query = urllib.parse.urlencode(params or {})
    suffix = f"?{query}" if query else ""
    with urllib.request.urlopen(f"{base}{path}{suffix}", timeout=5) as response:
        return json.loads(response.read().decode("utf-8"))


def protocols(edge):
    return set(edge.get("protocols") or [])


def sources(edge):
    return set(edge.get("observation_sources") or [])


def target_endpoint_event(event):
    return (
        event.get("protocol") == 13
        and event.get("namespace") == demo_ns
        and (event.get("pod_name") or "").startswith(target_event_pod_prefix)
        and event.get("direction") == expected_direction
        and event.get("remote_kind") == expected_remote_kind
        and (event.get("remote_ip") or 0) > 0
        and (
            (event.get("remote_port") or 0) > 0
            if expected_remote_port is None
            else event.get("remote_port") == expected_remote_port
        )
        and event.get("fd", 0) > 0
    )


def target_event(event):
    return (
        target_endpoint_event(event)
        and event.get("http_method") == "GET"
        and event.get("http_path") == "/tls-target"
        and event.get("http_status") == 200
        and (event.get("latency_ms") or 0) > 0
    )


def target_grpc_event(event):
    return (
        target_endpoint_event(event)
        and event.get("grpc_path") == "/grpcbin.GRPCBin/Empty"
        and event.get("grpc_status") == 0
        and (event.get("grpc_stream_id") or 0) > 0
        and (event.get("latency_ms") or 0) > 0
    )


def control_event(event):
    return (
        event.get("protocol") == 13
        and (
            (event.get("pod_name") or "").startswith(control_event_pod_prefix)
            or event.get("http_path") == "/tls-control"
            or event.get("grpc_path") == "/grpcbin.GRPCBin/Control"
        )
    )


def target_edge(edge):
    return (
        edge.get("source") == target_src
        and edge.get("target") == target_dst
        and "http" in protocols(edge)
        and "tls" not in protocols(edge)
        and "metrics" in sources(edge)
        and bool(edge.get("has_semantic_metrics"))
        and (edge.get("semantic_count") or 0) > 0
        and (edge.get("method_count") or 0) > 0
    )


def target_grpc_edge(edge):
    return (
        edge.get("source") == target_src
        and edge.get("target") == target_dst
        and "grpc" in protocols(edge)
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


def fetch_latency(edge, protocol):
    return fetch(
        "/api/v1/topology/edge/latency",
        {
            "src": edge.get("source", ""),
            "dst": edge.get("target", ""),
            "protocol": protocol,
            "window": window_seconds,
        },
    )


def latency_matches(latency, protocol, method, path):
    return bool(
        latency
        and (latency.get("sample_count") or 0) > 0
        and (latency.get("avg_latency_ms") or 0) > 0
        and any(
            item.get("protocol") == protocol
            and item.get("method") == method
            and item.get("path") == path
            and (item.get("total") or 0) > 0
            for item in latency.get("methods") or []
        )
    )


def payload_clean(events_response):
    body = json.dumps(events_response).lower()
    if "must-not-leak" in body or "authorization:" in body or "cookie:" in body:
        return False
    return all("payload" not in event for event in events_response.get("events") or [])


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
        matching_grpc_events = [event for event in events if target_grpc_event(event)]
        matching_grpc_edges = [edge for edge in edges if target_grpc_edge(edge)]
        control_events = [event for event in events if control_event(event)]
        control_edges = [edge for edge in edges if control_edge(edge)]
        telemetry = telemetry_summary(agents_response)
        http_latency = None
        if matching_edges:
            http_latency = fetch_latency(matching_edges[0], "http")
        http_latency_ok = latency_matches(http_latency, "http", "GET", "/tls-target")
        grpc_latency = None
        if matching_grpc_edges:
            grpc_latency = fetch_latency(matching_grpc_edges[0], "grpc")
        grpc_latency_ok = latency_matches(grpc_latency, "grpc", "gRPC", "/grpcbin.GRPCBin/Empty")
        server = agents_response.get("server") or {}
        last = {
            "capture_side": capture_side,
            "expect_grpc": expect_grpc,
            "expected_direction": expected_direction,
            "expected_remote_kind": expected_remote_kind,
            "expected_remote_port": expected_remote_port,
            "target_event_count": len(matching_events),
            "target_edge_count": len(matching_edges),
            "target_grpc_event_count": len(matching_grpc_events),
            "target_grpc_edge_count": len(matching_grpc_edges),
            "control_event_count": len(control_events),
            "control_semantic_edge_count": len(control_edges),
            "payload_clean": payload_clean(events_response),
            "http_latency_ok": http_latency_ok,
            "grpc_latency_ok": grpc_latency_ok,
            "telemetry": telemetry,
            "server_drops": {
                "hub_client_drops": server.get("hub_client_drops") or 0,
                "store_subscriber_drops": server.get("store_subscriber_drops") or 0,
            },
            "sample_event": matching_events[-1] if matching_events else None,
            "sample_grpc_event": matching_grpc_events[-1] if matching_grpc_events else None,
            "sample_edge": matching_edges[0] if matching_edges else None,
            "sample_grpc_edge": matching_grpc_edges[0] if matching_grpc_edges else None,
            "http_latency": http_latency,
            "grpc_latency": grpc_latency,
        }
        passed = (
            bool(matching_events)
            and bool(matching_edges)
            and (
                not expect_grpc
                or (bool(matching_grpc_events) and bool(matching_grpc_edges) and grpc_latency_ok)
            )
            and not control_events
            and not control_edges
            and last["payload_clean"]
            and http_latency_ok
            and telemetry["connected"] == 1
            and telemetry["submitted"] > 0
            and telemetry["reserve_failed"] == 0
            and telemetry["events_dropped"] == 0
            and last["server_drops"]["hub_client_drops"] == 0
            and last["server_drops"]["store_subscriber_drops"] == 0
        )
        if passed:
            print("[openssl-http] summary")
            if output == "summary":
                last["sample_event"] = {
                    key: last["sample_event"].get(key)
                    for key in ("protocol", "namespace", "pod_name", "fd", "direction", "remote_ip", "remote_port", "remote_kind", "http_method", "http_path", "http_status", "latency_ms")
                }
                if last["sample_grpc_event"]:
                    last["sample_grpc_event"] = {
                        key: last["sample_grpc_event"].get(key)
                        for key in ("protocol", "namespace", "pod_name", "fd", "direction", "remote_ip", "remote_port", "remote_kind", "grpc_path", "grpc_status", "grpc_stream_id", "latency_ms")
                    }
                if last["http_latency"]:
                    last["http_latency"] = {
                        key: last["http_latency"].get(key)
                        for key in ("sample_count", "avg_latency_ms", "p50_ms", "p95_ms", "p99_ms", "methods")
                    }
                if last["grpc_latency"]:
                    last["grpc_latency"] = {
                        key: last["grpc_latency"].get(key)
                        for key in ("sample_count", "avg_latency_ms", "p50_ms", "p95_ms", "p99_ms", "methods")
                    }
            print(json.dumps(last, indent=2, sort_keys=True))
            print("[openssl-http] PASS")
            sys.exit(0)
    except Exception as exc:
        last = {"error": str(exc)}
    time.sleep(2)

print("[openssl-http] FAIL", file=sys.stderr)
print(json.dumps(last, indent=2, sort_keys=True), file=sys.stderr)
sys.exit(1)
PY
