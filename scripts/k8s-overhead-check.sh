#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
LOCAL_PORT="${NEFI_OVERHEAD_LOCAL_PORT:-18089}"
DURATION_SECONDS="${NEFI_OVERHEAD_DURATION_SECONDS:-30}"
MAX_DROP_DELTA="${NEFI_OVERHEAD_MAX_DROP_DELTA:-0}"
OUTPUT="${NEFI_OVERHEAD_OUTPUT:-full}"
PROTOCOL_CONTEXT="${NEFI_OVERHEAD_PROTOCOL:-base}"
MAX_AGENT_CPU_MILLICORES="${NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES:-}"
MAX_AGENT_MEMORY_MIB="${NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB:-}"
MAX_SERVER_CPU_MILLICORES="${NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES:-}"
MAX_SERVER_MEMORY_MIB="${NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB:-}"
EXPECTED_CONNECTED_AGENTS="${NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS:-}"
RESOURCE_WAIT_SECONDS="${NEFI_OVERHEAD_RESOURCE_WAIT_SECONDS:-60}"
RESOURCE_SAMPLE_INTERVAL_SECONDS="${NEFI_OVERHEAD_RESOURCE_SAMPLE_INTERVAL_SECONDS:-5}"

case "$OUTPUT" in
  full|summary)
    ;;
  *)
    echo "[overhead] NEFI_OVERHEAD_OUTPUT must be full or summary, got: ${OUTPUT}" >&2
    exit 2
    ;;
esac

if [[ ! "$PROTOCOL_CONTEXT" =~ ^[A-Za-z0-9_.-]+$ ]]; then
  echo "[overhead] NEFI_OVERHEAD_PROTOCOL must be a safe label matching [A-Za-z0-9_.-]+, got: ${PROTOCOL_CONTEXT}" >&2
  exit 2
fi

validate_positive_integer() {
  local name="$1"
  local value="$2"

  if [[ ! "$value" =~ ^[1-9][0-9]*$ ]]; then
    echo "[overhead] ${name} must be a positive integer, got: ${value}" >&2
    exit 2
  fi
}

validate_nonnegative_integer() {
  local name="$1"
  local value="$2"

  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "[overhead] ${name} must be a non-negative integer, got: ${value}" >&2
    exit 2
  fi
}

validate_optional_positive_integer() {
  local name="$1"
  local value="$2"

  if [ -z "$value" ]; then
    return 0
  fi
  validate_positive_integer "$name" "$value"
}

validate_optional_nonnegative_number() {
  local name="$1"
  local value="$2"

  if [ -z "$value" ]; then
    return 0
  fi
  if [[ ! "$value" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    echo "[overhead] ${name} must be a non-negative number, got: ${value}" >&2
    exit 2
  fi
}

validate_positive_integer "NEFI_OVERHEAD_DURATION_SECONDS" "$DURATION_SECONDS"
validate_nonnegative_integer "NEFI_OVERHEAD_MAX_DROP_DELTA" "$MAX_DROP_DELTA"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES" "$MAX_AGENT_CPU_MILLICORES"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB" "$MAX_AGENT_MEMORY_MIB"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES" "$MAX_SERVER_CPU_MILLICORES"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB" "$MAX_SERVER_MEMORY_MIB"
validate_optional_positive_integer "NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS" "$EXPECTED_CONNECTED_AGENTS"
validate_nonnegative_integer "NEFI_OVERHEAD_RESOURCE_WAIT_SECONDS" "$RESOURCE_WAIT_SECONDS"
validate_positive_integer "NEFI_OVERHEAD_RESOURCE_SAMPLE_INTERVAL_SECONDS" "$RESOURCE_SAMPLE_INTERVAL_SECONDS"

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
echo "[overhead] protocol context: ${PROTOCOL_CONTEXT}"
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

python3 - "$LOCAL_PORT" "$DURATION_SECONDS" "$MAX_DROP_DELTA" "$OUTPUT" "$KUBECTL" "$NEFI_NAMESPACE" "$PROTOCOL_CONTEXT" "$MAX_AGENT_CPU_MILLICORES" "$MAX_AGENT_MEMORY_MIB" "$MAX_SERVER_CPU_MILLICORES" "$MAX_SERVER_MEMORY_MIB" "$EXPECTED_CONNECTED_AGENTS" "$RESOURCE_WAIT_SECONDS" "$RESOURCE_SAMPLE_INTERVAL_SECONDS" <<'PY'
import json
import math
import statistics
import subprocess
import sys
import time
import urllib.request

port = sys.argv[1]
duration = int(sys.argv[2])
max_drop_delta = int(sys.argv[3])
output = sys.argv[4]
kubectl = sys.argv[5]
namespace = sys.argv[6]
protocol_context = sys.argv[7]
expected_connected_agents = int(sys.argv[12]) if sys.argv[12] else None
resource_wait_seconds = int(sys.argv[13])
resource_sample_interval_seconds = int(sys.argv[14])
base = f"http://127.0.0.1:{port}"

if output not in ("full", "summary"):
    print(f"[overhead] FAIL: NEFI_OVERHEAD_OUTPUT must be full or summary, got {output!r}", file=sys.stderr)
    sys.exit(2)


def optional_nonnegative_float(name, value):
    value = (value or "").strip()
    if value == "":
        return None
    try:
        parsed = float(value)
    except ValueError:
        print(f"[overhead] FAIL: {name} must be a number, got {value!r}", file=sys.stderr)
        sys.exit(2)
    if not math.isfinite(parsed) or parsed < 0:
        print(f"[overhead] FAIL: {name} must be non-negative, got {value!r}", file=sys.stderr)
        sys.exit(2)
    return parsed


resource_thresholds = {
    "agent_cpu_millicores": optional_nonnegative_float("NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES", sys.argv[8]),
    "agent_memory_mib": optional_nonnegative_float("NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB", sys.argv[9]),
    "server_cpu_millicores": optional_nonnegative_float("NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES", sys.argv[10]),
    "server_memory_mib": optional_nonnegative_float("NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB", sys.argv[11]),
}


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
            "events_filtered": telemetry.get("events_filtered") or 0,
            "events_enqueued": telemetry.get("events_enqueued") or 0,
            "events_sent": telemetry.get("events_sent") or 0,
            "conn_hints_sent": telemetry.get("conn_hints_sent") or 0,
            "telemetry_sent": telemetry.get("telemetry_sent") or 0,
            "events_dropped": telemetry.get("events_dropped") or 0,
            "conn_hints_dropped": telemetry.get("conn_hints_dropped") or 0,
            "telemetry_dropped": telemetry.get("telemetry_dropped") or 0,
            "bpf_main_events_submitted": telemetry.get("bpf_main_events_submitted") or 0,
            "bpf_main_ringbuf_reserve_failed": telemetry.get("bpf_main_ringbuf_reserve_failed") or 0,
            "bpf_grpc_events_submitted": telemetry.get("bpf_grpc_events_submitted") or 0,
            "bpf_grpc_ringbuf_reserve_failed": telemetry.get("bpf_grpc_ringbuf_reserve_failed") or 0,
            "bpf_ssl_events_submitted": telemetry.get("bpf_ssl_events_submitted") or 0,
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


def expected_agents_connected(snapshot):
    if expected_connected_agents is not None:
        return snapshot["connected"] == expected_connected_agents
    return snapshot["total"] > 0 and snapshot["connected"] == snapshot["total"]


def parse_cpu_millicores(raw):
    raw = (raw or "").strip()
    if raw.endswith("n"):
        value = float(raw[:-1]) / 1_000_000
        return value if math.isfinite(value) else None
    if raw.endswith("u"):
        value = float(raw[:-1]) / 1_000
        return value if math.isfinite(value) else None
    if raw.endswith("m"):
        value = float(raw[:-1])
        return value if math.isfinite(value) else None
    value = float(raw) * 1000
    return value if math.isfinite(value) else None


def parse_memory_mib(raw):
    raw = (raw or "").strip()
    units = {
        "Ki": 1 / 1024,
        "Mi": 1,
        "Gi": 1024,
        "Ti": 1024 * 1024,
        "K": 1 / 1000,
        "M": 1000 / 1024,
        "G": 1000 * 1000 / 1024,
    }
    for suffix, multiplier in units.items():
        if raw.endswith(suffix):
            value = float(raw[: -len(suffix)]) * multiplier
            return value if math.isfinite(value) else None
    value = float(raw) / (1024 * 1024)
    return value if math.isfinite(value) else None


def pod_role(name):
    if name.startswith("nefi-agent-"):
        return "agent"
    if name.startswith("nefi-server-"):
        return "server"
    return "other"


def fetch_pod_nodes():
    try:
        output = subprocess.check_output(
            [kubectl, "get", "pods", "-n", namespace, "-o", "json"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=10,
        )
        payload = json.loads(output)
    except Exception:
        return {}

    nodes = {}
    for item in payload.get("items") or []:
        metadata = item.get("metadata") or {}
        spec = item.get("spec") or {}
        name = metadata.get("name")
        node_name = spec.get("nodeName")
        if isinstance(name, str) and isinstance(node_name, str) and node_name:
            nodes[name] = node_name
    return nodes


def fetch_resources():
    pod_nodes = fetch_pod_nodes()
    try:
        output = subprocess.check_output(
            [kubectl, "top", "pods", "-n", namespace, "--no-headers"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=10,
        )
    except Exception as exc:
        return {"available": False, "error": str(exc), "pods": {}}

    pods = {}
    for line in output.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        name, cpu_raw, memory_raw = parts[0], parts[1], parts[2]
        try:
            pods[name] = {
                "role": pod_role(name),
                "node_name": pod_nodes.get(name, ""),
                "cpu": cpu_raw,
                "memory": memory_raw,
                "cpu_millicores": parse_cpu_millicores(cpu_raw),
                "memory_mib": parse_memory_mib(memory_raw),
            }
            if pods[name]["cpu_millicores"] is None or pods[name]["memory_mib"] is None:
                pods[name]["parse_error"] = True
        except (TypeError, ValueError):
            pods[name] = {
                "role": pod_role(name),
                "node_name": pod_nodes.get(name, ""),
                "cpu": cpu_raw,
                "memory": memory_raw,
                "parse_error": True,
            }
    return {"available": True, "pods": pods}


def resource_samples_ready(resources, agent_snapshot):
    if not compact_thresholds() or not resources.get("available"):
        return not compact_thresholds()

    expected_agent_nodes = {
        node
        for node, detail in (agent_snapshot.get("agents") or {}).items()
        if detail.get("connected") is True
    }
    sampled_agent_nodes = []
    server_samples = 0
    for values in (resources.get("pods") or {}).values():
        role = values.get("role")
        if role == "agent":
            sampled_agent_nodes.append(values.get("node_name") or "")
        elif role == "server":
            server_samples += 1
        else:
            continue
        if values.get("parse_error"):
            return False
        if values.get("cpu_millicores") is None or values.get("memory_mib") is None:
            return False

    return (
        len(sampled_agent_nodes) == len(expected_agent_nodes)
        and set(sampled_agent_nodes) == expected_agent_nodes
        and server_samples > 0
    )


def fetch_resources_with_wait(agent_snapshot):
    resources = fetch_resources()
    if resource_samples_ready(resources, agent_snapshot) or not compact_thresholds():
        return resources

    deadline = time.monotonic() + resource_wait_seconds
    if resource_wait_seconds > 0:
        print(
            f"[overhead] waiting up to {resource_wait_seconds}s for complete metrics-server pod samples",
            file=sys.stderr,
        )
    while time.monotonic() < deadline:
        time.sleep(min(2, max(0, deadline - time.monotonic())))
        resources = fetch_resources()
        if resource_samples_ready(resources, agent_snapshot):
            break
    return resources


def aggregate_resource_samples(samples):
    available_samples = [sample for sample in samples if sample.get("available")]
    if not available_samples:
        return samples[-1] if samples else {"available": False, "pods": {}}

    pod_names = sorted({
        pod_name
        for sample in available_samples
        for pod_name in (sample.get("pods") or {})
    })
    pods = {}
    for pod_name in pod_names:
        entries = [
            sample["pods"][pod_name]
            for sample in available_samples
            if pod_name in (sample.get("pods") or {})
        ]
        cpu_values = [entry.get("cpu_millicores") for entry in entries]
        memory_values = [entry.get("memory_mib") for entry in entries]
        if (
            not entries
            or any(not isinstance(value, (int, float)) or isinstance(value, bool) for value in cpu_values)
            or any(not isinstance(value, (int, float)) or isinstance(value, bool) for value in memory_values)
        ):
            pods[pod_name] = dict(entries[-1]) if entries else {"parse_error": True}
            pods[pod_name]["parse_error"] = True
            continue

        cpu_p50 = float(statistics.median(cpu_values))
        memory_p50 = float(statistics.median(memory_values))
        pods[pod_name] = {
            **entries[-1],
            "cpu": f"{cpu_p50:g}m",
            "memory": f"{memory_p50:g}Mi",
            "cpu_millicores": cpu_p50,
            "cpu_millicores_max": float(max(cpu_values)),
            "memory_mib": memory_p50,
            "memory_mib_max": float(max(memory_values)),
            "sample_count": len(entries),
        }
    return {
        "available": True,
        "pods": pods,
        "sample_count": len(available_samples),
        "sample_interval_seconds": resource_sample_interval_seconds,
    }


def compact_thresholds():
    return {key: value for key, value in resource_thresholds.items() if value is not None}


def resource_failures(resources):
    thresholds = compact_thresholds()
    if not thresholds:
        return []
    if not resources.get("available"):
        return ["resources:metrics_unavailable"]

    failures = []
    seen_roles = set()
    for pod, values in sorted((resources.get("pods") or {}).items()):
        role = values.get("role")
        if role == "agent":
            cpu_limit = resource_thresholds["agent_cpu_millicores"]
            memory_limit = resource_thresholds["agent_memory_mib"]
        elif role == "server":
            cpu_limit = resource_thresholds["server_cpu_millicores"]
            memory_limit = resource_thresholds["server_memory_mib"]
        else:
            continue

        seen_roles.add(role)
        if values.get("parse_error"):
            failures.append(f"{pod}:resource_parse_error")
            continue
        if role == "agent" and not values.get("node_name"):
            failures.append(f"{pod}:resource_node_missing")
        cpu_value = values.get("cpu_millicores_max", values.get("cpu_millicores", 0))
        memory_value = values.get("memory_mib_max", values.get("memory_mib", 0))
        if cpu_limit is not None and cpu_value > cpu_limit:
            failures.append(f"{pod}:cpu_millicores={cpu_value:.3f}>{cpu_limit:.3f}")
        if memory_limit is not None and memory_value > memory_limit:
            failures.append(f"{pod}:memory_mib={memory_value:.3f}>{memory_limit:.3f}")
    if "agent" not in seen_roles:
        failures.append("resources:agent_sample_missing")
    if "server" not in seen_roles:
        failures.append("resources:server_sample_missing")
    return failures


def deltas(before, after):
    keys = [
        "events_read",
        "events_filtered",
        "events_enqueued",
        "events_sent",
        "conn_hints_sent",
        "telemetry_sent",
        "events_dropped",
        "conn_hints_dropped",
        "telemetry_dropped",
        "bpf_main_events_submitted",
        "bpf_main_ringbuf_reserve_failed",
        "bpf_grpc_events_submitted",
        "bpf_grpc_ringbuf_reserve_failed",
        "bpf_ssl_events_submitted",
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
    rate_keys = [
        "events_read",
        "events_filtered",
        "events_enqueued",
        "events_sent",
        "conn_hints_sent",
        "telemetry_sent",
        "bpf_main_events_submitted",
        "bpf_grpc_events_submitted",
        "bpf_ssl_events_submitted",
    ]
    out = {}
    for node, values in delta.items():
        out[node] = {key + "_per_sec": values.get(key, 0) / duration for key in rate_keys}
    return out


def server_deltas(before, after):
    keys = ["store_subscriber_drops", "hub_client_drops"]
    before_server = before.get("server") or {}
    after_server = after.get("server") or {}
    return {key: (after_server.get(key) or 0) - (before_server.get(key) or 0) for key in keys}


def overhead_verdict(failures):
    categories = []
    for failure in failures:
        if failure == "not_all_agents_connected":
            categories.append("agent_connectivity")
        elif "_ringbuf_reserve_failed_delta=" in failure:
            categories.append("bpf_ringbuf_pressure")
        elif any(token in failure for token in (
            ":events_dropped_delta=",
            ":conn_hints_dropped_delta=",
            ":telemetry_dropped_delta=",
        )):
            categories.append("agent_sender_drop")
        elif failure.startswith("server:"):
            categories.append("server_backpressure")
        elif (
            failure.startswith("resources:")
            or ":resource_parse_error" in failure
            or ":cpu_millicores=" in failure
            or ":memory_mib=" in failure
        ):
            categories.append("resource_budget")
        elif ":grpc_uprobe_failed=" in failure or ":grpc_uprobe_retry_pending=" in failure:
            categories.append("grpc_uprobe_attach")
        else:
            categories.append("unknown")

    ordered = []
    for category in categories:
        if category not in ordered:
            ordered.append(category)

    if not ordered:
        return {
            "status": "pass",
            "primary_cause": "none",
            "causes": [],
            "reason": "No drop, reserve failure, resource budget, gRPC uprobe, or server backpressure failure was observed.",
            "action": "Continue canary or promotion validation for this protocol context.",
        }

    if len(ordered) == 1:
        primary = ordered[0]
    else:
        primary = "mixed"

    actions = {
        "agent_connectivity": "Check agent rollout, node scheduling, and collector connectivity before judging protocol overhead.",
        "bpf_ringbuf_pressure": "Reduce enabled protocol scope or event rate, then check BPF ring buffer reserve failures again.",
        "agent_sender_drop": "Check agent sender queue, collector connectivity, and event burst rate; consider reducing scope or increasing sender_queue_size in canary.",
        "server_backpressure": "Reduce UI/WebSocket clients or server consumers; check store and hub backpressure before expanding.",
        "resource_budget": "Increase canary resource budget or reduce scope before promotion.",
        "grpc_uprobe_attach": "Narrow gRPC uprobe targets or inspect attach failure reasons before treating this as protocol parser overhead.",
        "unknown": "Inspect the raw overhead failures list and logs before promotion.",
        "mixed": "Multiple overhead failure classes were observed; address the listed causes before promotion.",
    }

    return {
        "status": "fail",
        "primary_cause": primary,
        "causes": ordered,
        "reason": "; ".join(failures),
        "action": actions.get(primary, actions["unknown"]),
    }


def summarize_overhead(summary):
    after_agents = summary["after"]["agents"]
    return {
        "protocol": summary["protocol"],
        "duration_seconds": summary["duration_seconds"],
        "max_drop_delta": summary["max_drop_delta"],
        "expected_connected_agents": summary["expected_connected_agents"],
        "verdict": summary["verdict"],
        "agents": {
            "before_connected": summary["before"]["connected"],
            "before_total": summary["before"]["total"],
            "before_nodes": sorted(summary["before"]["agents"]),
            "after_connected": summary["after"]["connected"],
            "after_total": summary["after"]["total"],
            "after_nodes": sorted(summary["after"]["agents"]),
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
        "resources": {
            "after": summary["resources"]["after"],
            "failures": summary["resources"]["failures"],
            "thresholds": summary["resources"]["thresholds"],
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
if not expected_agents_connected(before):
    expectation = expected_connected_agents if expected_connected_agents is not None else f"all {before['total']}"
    print(f"[overhead] FAIL: expected {expectation} agent(s) to be connected")
    print(json.dumps(before, indent=2, sort_keys=True))
    sys.exit(1)
resources_before = fetch_resources_with_wait(before)

resource_samples = [resources_before]
resource_deadline = time.monotonic() + duration
while True:
    remaining = resource_deadline - time.monotonic()
    if remaining <= 0:
        break
    time.sleep(min(resource_sample_interval_seconds, remaining))
    sample = fetch_resources()
    if resource_samples_ready(sample, before):
        resource_samples.append(sample)

after = fetch_agents()
resources_end = fetch_resources_with_wait(after)
if resource_samples_ready(resources_end, after):
    resource_samples.append(resources_end)
resources_after = aggregate_resource_samples(resource_samples)
delta = deltas(before, after)
rate = rates(delta, duration)
server_delta = server_deltas(before, after)
failures = []
resource_failure_list = resource_failures(resources_after)

checked_agent_delta_keys = [
    "events_dropped",
    "conn_hints_dropped",
    "telemetry_dropped",
    "bpf_main_ringbuf_reserve_failed",
    "bpf_grpc_ringbuf_reserve_failed",
    "bpf_ssl_ringbuf_reserve_failed",
]

if not expected_agents_connected(after):
    failures.append("not_all_agents_connected")

for node, values in delta.items():
    for key in checked_agent_delta_keys:
        value = values.get(key, 0)
        if value > max_drop_delta:
            failures.append(f"{node}:{key}_delta={value}")

for key, value in server_delta.items():
    if value > max_drop_delta:
        failures.append(f"server:{key}_delta={value}")

failures.extend(resource_failure_list)

for node, values in after["agents"].items():
    if values.get("grpc_uprobe_failed", 0) > 0:
        failures.append(f"{node}:grpc_uprobe_failed={values['grpc_uprobe_failed']}")
    if values.get("grpc_uprobe_retry_pending", 0) > 0:
        failures.append(f"{node}:grpc_uprobe_retry_pending={values['grpc_uprobe_retry_pending']}")

summary = {
    "protocol": protocol_context,
    "duration_seconds": duration,
    "max_drop_delta": max_drop_delta,
    "expected_connected_agents": expected_connected_agents,
    "before": before,
    "after": after,
    "delta": delta,
    "server_delta": server_delta,
    "rates": rate,
    "resources": {
        "before": resources_before,
        "after": resources_after,
        "thresholds": compact_thresholds(),
        "failures": resource_failure_list,
    },
    "failures": failures,
}
summary["verdict"] = overhead_verdict(failures)

if failures:
    print("[overhead] FAIL")
    print(json.dumps(summary, indent=2, sort_keys=True))
    sys.exit(1)

print("[overhead] PASS")
print_success(summary)
PY
