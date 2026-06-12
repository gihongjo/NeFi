#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
LOCAL_PORT="${NEFI_OVERHEAD_LOCAL_PORT:-18089}"
DURATION_SECONDS="${NEFI_OVERHEAD_DURATION_SECONDS:-30}"
MAX_DROP_DELTA="${NEFI_OVERHEAD_MAX_DROP_DELTA:-0}"
OUTPUT="${NEFI_OVERHEAD_OUTPUT:-full}"

case "$OUTPUT" in
  full|summary)
    ;;
  *)
    echo "[overhead] NEFI_OVERHEAD_OUTPUT must be full or summary, got: ${OUTPUT}" >&2
    exit 2
    ;;
esac

pf_log="${TMPDIR:-/tmp}/nefi-overhead-port-forward.$$"
pf_pid=""

cleanup() {
  if [ -n "$pf_pid" ] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$pf_log"
}
trap cleanup EXIT INT TERM

echo "[overhead] checking nefi-server service in namespace ${NEFI_NAMESPACE}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null

echo "[overhead] current nefi pod resources, if metrics-server is available"
"$KUBECTL" top pods -n "$NEFI_NAMESPACE" --no-headers 2>/dev/null || true

echo "[overhead] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[overhead] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null

python3 - "$LOCAL_PORT" "$DURATION_SECONDS" "$MAX_DROP_DELTA" "$OUTPUT" <<'PY'
import json
import sys
import time
import urllib.request

port = sys.argv[1]
duration = int(sys.argv[2])
max_drop_delta = int(sys.argv[3])
output = sys.argv[4]
base = f"http://127.0.0.1:{port}"

if output not in ("full", "summary"):
    print(f"[overhead] FAIL: NEFI_OVERHEAD_OUTPUT must be full or summary, got {output!r}", file=sys.stderr)
    sys.exit(2)


def fetch_agents():
    with urllib.request.urlopen(f"{base}/api/v1/agents", timeout=5) as res:
        payload = json.loads(res.read().decode("utf-8"))
    agents = payload.get("agents") or []
    by_node = {}
    for agent in agents:
        node = agent.get("node_name") or agent.get("id") or "unknown"
        telemetry = agent.get("telemetry") or {}
        by_node[node] = {
            "connected": bool(agent.get("connected")),
            "conn_hints_received": agent.get("conn_hints_received") or 0,
            "events_read": telemetry.get("events_read") or 0,
            "events_sent": telemetry.get("events_sent") or 0,
            "conn_hints_sent": telemetry.get("conn_hints_sent") or 0,
            "telemetry_sent": telemetry.get("telemetry_sent") or 0,
            "events_dropped": telemetry.get("events_dropped") or 0,
            "conn_hints_dropped": telemetry.get("conn_hints_dropped") or 0,
            "telemetry_dropped": telemetry.get("telemetry_dropped") or 0,
            "bpf_main_ringbuf_reserve_failed": telemetry.get("bpf_main_ringbuf_reserve_failed") or 0,
            "bpf_grpc_ringbuf_reserve_failed": telemetry.get("bpf_grpc_ringbuf_reserve_failed") or 0,
            "bpf_ssl_ringbuf_reserve_failed": telemetry.get("bpf_ssl_ringbuf_reserve_failed") or 0,
            "grpc_uprobe_attached": telemetry.get("grpc_uprobe_attached") or 0,
            "grpc_uprobe_failed": telemetry.get("grpc_uprobe_failed") or 0,
            "grpc_uprobe_retry_pending": telemetry.get("grpc_uprobe_retry_pending") or 0,
        }
    return {
        "connected": payload.get("connected") or 0,
        "total": payload.get("total") or 0,
        "agents": by_node,
        "server": payload.get("server") or {},
    }


def deltas(before, after):
    keys = [
        "events_read",
        "events_sent",
        "conn_hints_sent",
        "telemetry_sent",
        "events_dropped",
        "conn_hints_dropped",
        "telemetry_dropped",
        "bpf_main_ringbuf_reserve_failed",
        "bpf_grpc_ringbuf_reserve_failed",
        "bpf_ssl_ringbuf_reserve_failed",
    ]
    out = {}
    for node, current in after["agents"].items():
        previous = before["agents"].get(node, {})
        out[node] = {key: current.get(key, 0) - previous.get(key, 0) for key in keys}
    return out


def rates(delta, duration):
    if duration <= 0:
        return {}
    rate_keys = ["events_read", "events_sent", "conn_hints_sent", "telemetry_sent"]
    out = {}
    for node, values in delta.items():
        out[node] = {key + "_per_sec": values.get(key, 0) / duration for key in rate_keys}
    return out


def server_deltas(before, after):
    keys = ["store_subscriber_drops", "hub_client_drops"]
    before_server = before.get("server") or {}
    after_server = after.get("server") or {}
    return {key: (after_server.get(key) or 0) - (before_server.get(key) or 0) for key in keys}


def summarize_overhead(summary):
    after_agents = summary["after"]["agents"]
    return {
        "duration_seconds": summary["duration_seconds"],
        "max_drop_delta": summary["max_drop_delta"],
        "agents": {
            "before_connected": summary["before"]["connected"],
            "before_total": summary["before"]["total"],
            "after_connected": summary["after"]["connected"],
            "after_total": summary["after"]["total"],
            "by_node": {
                node: {
                    "connected": after_agents.get(node, {}).get("connected", False),
                    "grpc_uprobe_attached": after_agents.get(node, {}).get("grpc_uprobe_attached", 0),
                    "grpc_uprobe_failed": after_agents.get(node, {}).get("grpc_uprobe_failed", 0),
                    "grpc_uprobe_retry_pending": after_agents.get(node, {}).get("grpc_uprobe_retry_pending", 0),
                    "delta": summary["delta"].get(node, {}),
                    "rates": summary["rates"].get(node, {}),
                }
                for node in sorted(after_agents)
            },
        },
        "server_delta": summary["server_delta"],
        "failures": summary["failures"],
    }


def print_success(summary):
    if output == "summary":
        print(json.dumps(summarize_overhead(summary), indent=2, sort_keys=True))
        return
    print(json.dumps(summary, indent=2, sort_keys=True))


before = fetch_agents()
if before["total"] == 0 or before["connected"] != before["total"]:
    print("[overhead] FAIL: expected all agents to be connected")
    print(json.dumps(before, indent=2, sort_keys=True))
    sys.exit(1)

time.sleep(duration)

after = fetch_agents()
delta = deltas(before, after)
rate = rates(delta, duration)
server_delta = server_deltas(before, after)
failures = []

checked_agent_delta_keys = [
    "events_dropped",
    "conn_hints_dropped",
    "telemetry_dropped",
    "bpf_main_ringbuf_reserve_failed",
    "bpf_grpc_ringbuf_reserve_failed",
    "bpf_ssl_ringbuf_reserve_failed",
]

if after["total"] == 0 or after["connected"] != after["total"]:
    failures.append("not_all_agents_connected")

for node, values in delta.items():
    for key in checked_agent_delta_keys:
        value = values.get(key, 0)
        if value > max_drop_delta:
            failures.append(f"{node}:{key}_delta={value}")

for key, value in server_delta.items():
    if value > max_drop_delta:
        failures.append(f"server:{key}_delta={value}")

for node, values in after["agents"].items():
    if values.get("grpc_uprobe_failed", 0) > 0:
        failures.append(f"{node}:grpc_uprobe_failed={values['grpc_uprobe_failed']}")
    if values.get("grpc_uprobe_retry_pending", 0) > 0:
        failures.append(f"{node}:grpc_uprobe_retry_pending={values['grpc_uprobe_retry_pending']}")

summary = {
    "duration_seconds": duration,
    "max_drop_delta": max_drop_delta,
    "before": before,
    "after": after,
    "delta": delta,
    "server_delta": server_delta,
    "rates": rate,
    "failures": failures,
}

if failures:
    print("[overhead] FAIL")
    print(json.dumps(summary, indent=2, sort_keys=True))
    sys.exit(1)

print("[overhead] PASS")
print_success(summary)
PY
