#!/usr/bin/env python3
"""Compare baseline and protocol canary overhead summaries."""

from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path
from typing import Any


RATE_KEYS = (
    "events_read_per_sec",
    "events_filtered_per_sec",
    "events_enqueued_per_sec",
    "events_sent_per_sec",
    "conn_hints_sent_per_sec",
    "telemetry_sent_per_sec",
    "bpf_main_events_submitted_per_sec",
    "bpf_grpc_events_submitted_per_sec",
    "bpf_ssl_events_submitted_per_sec",
)

DELTA_KEYS = (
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
)

POSITIVE_DELTA_KEYS = (
    "events_read",
    "events_enqueued",
    "events_sent",
    "bpf_main_events_submitted",
)

POSITIVE_RATE_KEYS = (
    "events_read_per_sec",
    "events_enqueued_per_sec",
    "events_sent_per_sec",
    "bpf_main_events_submitted_per_sec",
)

SERVER_DELTA_KEYS = (
    "hub_client_drops",
    "store_subscriber_drops",
)

RESOURCE_METRICS = (
    ("agent_cpu_millicores", "agent", "cpu_millicores"),
    ("agent_memory_mib", "agent", "memory_mib"),
    ("server_cpu_millicores", "server", "cpu_millicores"),
    ("server_memory_mib", "server", "memory_mib"),
)

PROTOCOL_ALIASES = {
    "postgresql": "sql",
    "mysql": "sql",
    "mongodb": "mongo",
    "cql": "cassandra",
    "cql-live": "cassandra-live",
}

SUPPORTED_PROTOCOLS = {
    "base",
    "sql",
    "mysql-live",
    "kafka",
    "kafka-live",
    "amqp",
    "nats",
    "mongo",
    "cassandra",
    "cassandra-live",
    "openssl-http",
    "openssl-h2-grpc",
    "openssl-h2-grpc-custom-bio",
    "openssl-redis",
    "openssl-postgres",
    "openssl-mysql",
}

# Transport canaries use the same overhead evidence schema but are not semantic
# protocols and therefore do not participate in protocol promotion gates.
OVERHEAD_ONLY_PROTOCOLS = {"openssl-http", "openssl-h2-grpc", "openssl-h2-grpc-custom-bio", "openssl-redis", "openssl-postgres", "openssl-mysql"}


def nonnegative_finite_float(value: str) -> float:
    try:
        parsed = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(
            f"must be a non-negative finite number, got {value!r}",
        ) from exc
    if not math.isfinite(parsed) or parsed < 0:
        raise argparse.ArgumentTypeError(
            f"must be a non-negative finite number, got {value!r}",
        )
    return parsed


def canonical_protocol_label(value: str | None) -> str | None:
    if value is None:
        return None
    return PROTOCOL_ALIASES.get(value, value)


def expected_protocol_text(value: str | None) -> str:
    canonical = canonical_protocol_label(value)
    if canonical == value:
        return repr(value)
    return f"{canonical!r} (from {value!r})"


def add_supported_protocol_failures(
    label: str,
    value: str | None,
    failures: list[str],
    *,
    expected: bool = False,
) -> str | None:
    canonical = canonical_protocol_label(value)
    if canonical is None:
        return None
    if canonical not in SUPPORTED_PROTOCOLS:
        prefix = f"{label} expected protocol" if expected else f"{label} protocol"
        failures.append(f"{prefix}={value!r} is unsupported")
    return canonical


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Compare base and optional protocol overhead evidence summaries.",
    )
    parser.add_argument("--baseline", required=True, help="Baseline overhead log or JSON summary.")
    parser.add_argument("--candidate", required=True, help="Protocol canary overhead log or JSON summary.")
    parser.add_argument(
        "--baseline-protocol",
        default="base",
        help="Expected baseline overhead protocol label. Default: base.",
    )
    parser.add_argument(
        "--candidate-protocol",
        required=True,
        help="Expected candidate overhead protocol label.",
    )
    parser.add_argument(
        "--max-agent-cpu-delta-millicores",
        type=nonnegative_finite_float,
        help="Maximum candidate-baseline max agent CPU delta.",
    )
    parser.add_argument(
        "--max-agent-memory-delta-mib",
        type=nonnegative_finite_float,
        help="Maximum candidate-baseline max agent memory delta.",
    )
    parser.add_argument(
        "--max-server-cpu-delta-millicores",
        type=nonnegative_finite_float,
        help="Maximum candidate-baseline max server CPU delta.",
    )
    parser.add_argument(
        "--max-server-memory-delta-mib",
        type=nonnegative_finite_float,
        help="Maximum candidate-baseline max server memory delta.",
    )
    return parser.parse_args()


def extract_json_objects(text: str) -> list[dict[str, Any]]:
    decoder = json.JSONDecoder()
    objects: list[dict[str, Any]] = []
    pos = 0
    while True:
        start = text.find("{", pos)
        if start < 0:
            return objects
        try:
            obj, end = decoder.raw_decode(text[start:])
        except json.JSONDecodeError:
            pos = start + 1
            continue
        if isinstance(obj, dict):
            objects.append(obj)
        pos = start + end


def is_overhead_summary(obj: dict[str, Any]) -> bool:
    return (
        isinstance(obj.get("protocol"), str)
        and isinstance(obj.get("agents"), dict)
        and isinstance(obj.get("server_delta"), dict)
    )


def read_overhead_summary(path: str) -> dict[str, Any]:
    objects = extract_json_objects(Path(path).read_text(encoding="utf-8"))
    for obj in reversed(objects):
        if is_overhead_summary(obj):
            return obj
    raise SystemExit(f"[overhead-compare] no overhead summary found in {path}")


def number(value: Any) -> float | None:
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        parsed = float(value)
        return parsed if math.isfinite(parsed) else None
    try:
        parsed = float(str(value))
    except ValueError:
        return None
    return parsed if math.isfinite(parsed) else None


def required_mapping_number(mapping: Any, key: str) -> float | None:
    if not isinstance(mapping, dict) or key not in mapping:
        return None
    return number(mapping.get(key))


def required_mapping_int(mapping: Any, key: str) -> int | None:
    value = required_mapping_number(mapping, key)
    if value is None or not value.is_integer():
        return None
    return int(value)


def required_mapping_string_list(mapping: Any, key: str) -> list[str] | None:
    if not isinstance(mapping, dict):
        return None
    value = mapping.get(key)
    if not isinstance(value, list) or not value:
        return None
    if any(not isinstance(item, str) or not item for item in value):
        return None
    return value


def duration_seconds(summary: dict[str, Any]) -> float | None:
    value = number(summary.get("duration_seconds"))
    if value is None or value <= 0:
        return None
    return value


def role_resource_max(summary: dict[str, Any], role: str, metric: str) -> float | None:
    resources = summary.get("resources") or {}
    after = resources.get("after") if isinstance(resources, dict) else None
    if not isinstance(after, dict) or after.get("available") is not True:
        return None
    pods = after.get("pods") or {}
    values: list[float] = []
    for pod in pods.values():
        if not isinstance(pod, dict) or pod.get("role") != role:
            continue
        value = number(pod.get(metric))
        if value is not None:
            values.append(value)
    if not values:
        return None
    return max(values)


def agent_resource_by_node(summary: dict[str, Any], metric: str) -> dict[str, float]:
    resources = summary.get("resources") or {}
    after = resources.get("after") if isinstance(resources, dict) else None
    if not isinstance(after, dict) or after.get("available") is not True:
        return {}
    pods = after.get("pods") or {}
    values: dict[str, float] = {}
    for pod in pods.values():
        if not isinstance(pod, dict) or pod.get("role") != "agent":
            continue
        node_name = pod.get("node_name")
        value = number(pod.get(metric))
        if isinstance(node_name, str) and node_name and value is not None:
            values[node_name] = max(values.get(node_name, value), value)
    return values


def agent_resource_comparison(
    baseline: dict[str, Any],
    candidate: dict[str, Any],
    metric: str,
) -> dict[str, float | str | None]:
    baseline_by_node = agent_resource_by_node(baseline, metric)
    candidate_by_node = agent_resource_by_node(candidate, metric)
    common_nodes = sorted(set(baseline_by_node) & set(candidate_by_node))
    if common_nodes:
        node = max(common_nodes, key=lambda item: candidate_by_node[item] - baseline_by_node[item])
        return {
            "baseline": baseline_by_node[node],
            "candidate": candidate_by_node[node],
            "delta": candidate_by_node[node] - baseline_by_node[node],
            "node": node,
        }

    before = role_resource_max(baseline, "agent", metric)
    after = role_resource_max(candidate, "agent", metric)
    return {
        "baseline": before,
        "candidate": after,
        "delta": None if before is None or after is None else after - before,
        "node": None,
    }


def summed_agent_values(summary: dict[str, Any], section: str, keys: tuple[str, ...]) -> dict[str, float]:
    agents = (summary.get("agents") or {}).get("by_node") or {}
    out = {key: 0.0 for key in keys}
    for detail in agents.values():
        if not isinstance(detail, dict):
            continue
        values = detail.get(section) or {}
        if not isinstance(values, dict):
            continue
        for key in keys:
            out[key] += number(values.get(key)) or 0.0
    return out


def server_delta_values(summary: dict[str, Any]) -> dict[str, float]:
    server_delta = summary.get("server_delta") or {}
    return {
        key: required_mapping_number(server_delta, key) or 0.0
        for key in SERVER_DELTA_KEYS
    }


def compared_values(baseline: dict[str, float], candidate: dict[str, float]) -> dict[str, dict[str, float]]:
    keys = sorted(set(baseline) | set(candidate))
    return {
        key: {
            "baseline": baseline.get(key, 0.0),
            "candidate": candidate.get(key, 0.0),
            "delta": candidate.get(key, 0.0) - baseline.get(key, 0.0),
        }
        for key in keys
    }


def resource_comparison(baseline: dict[str, Any], candidate: dict[str, Any]) -> dict[str, dict[str, float | str | None]]:
    out: dict[str, dict[str, float | str | None]] = {}
    for label, role, metric in RESOURCE_METRICS:
        if role == "agent":
            out[label] = agent_resource_comparison(baseline, candidate, metric)
            continue
        before = role_resource_max(baseline, role, metric)
        after = role_resource_max(candidate, role, metric)
        out[label] = {
            "baseline": before,
            "candidate": after,
            "delta": None if before is None or after is None else after - before,
        }
    return out


def add_verdict_failures(label: str, summary: dict[str, Any], failures: list[str]) -> None:
    verdict = summary.get("verdict")
    if not isinstance(verdict, dict):
        failures.append(f"{label} verdict is missing")
    else:
        if verdict.get("status") != "pass":
            failures.append(f"{label} verdict.status={verdict.get('status')!r}, want 'pass'")
        for key in ("primary_cause", "reason", "action"):
            if not verdict.get(key):
                failures.append(f"{label} verdict.{key} is missing")
    if summary.get("failures"):
        failures.append(f"{label} failures={summary.get('failures')!r}")


def add_summary_schema_failures(label: str, summary: dict[str, Any], failures: list[str]) -> None:
    max_drop_delta = required_mapping_number(summary, "max_drop_delta")
    if max_drop_delta is None:
        failures.append(f"{label} max_drop_delta is missing or not numeric")
    elif max_drop_delta < 0:
        failures.append(f"{label} max_drop_delta={summary.get('max_drop_delta')}, want >= 0")

    agents = summary.get("agents")
    if not isinstance(agents, dict):
        failures.append(f"{label} agents is missing")
        agents = {}

    agent_counts: dict[str, int | None] = {}
    for key in ("before_connected", "before_total", "after_connected", "after_total"):
        value = required_mapping_int(agents, key)
        agent_counts[key] = value
        if value is None or value < 0:
            failures.append(f"{label} agents.{key} is missing or not a non-negative integer")
    for key in ("before_total", "after_total"):
        value = agent_counts.get(key)
        if value is not None and value <= 0:
            failures.append(f"{label} agents.{key} is not positive")

    expected_connected_agents = None
    if summary.get("expected_connected_agents") is not None:
        expected_connected_agents = required_mapping_int(summary, "expected_connected_agents")
        if expected_connected_agents is None or expected_connected_agents <= 0:
            failures.append(f"{label} expected_connected_agents is not a positive integer")
            expected_connected_agents = None

    before_expected = expected_connected_agents or agent_counts.get("before_total")
    after_expected = expected_connected_agents or agent_counts.get("after_total")
    if (
        agent_counts.get("before_connected") is not None
        and before_expected is not None
        and agent_counts.get("before_connected") != before_expected
    ):
        expected_label = "expected_connected_agents" if expected_connected_agents is not None else "before_total"
        failures.append(f"{label} before_connected does not match {expected_label}")
    if (
        agent_counts.get("after_connected") is not None
        and after_expected is not None
        and agent_counts.get("after_connected") != after_expected
    ):
        expected_label = "expected_connected_agents" if expected_connected_agents is not None else "after_total"
        failures.append(f"{label} after_connected does not match {expected_label}")
    if expected_connected_agents is not None:
        for key in ("before_total", "after_total"):
            total = agent_counts.get(key)
            if total is not None and expected_connected_agents > total:
                failures.append(f"{label} expected_connected_agents exceeds agents.{key}")
    if (
        agent_counts.get("before_total") is not None
        and agent_counts.get("after_total") is not None
        and agent_counts.get("before_total") != agent_counts.get("after_total")
    ):
        failures.append(f"{label} before_total does not match after_total")
    before_nodes = required_mapping_string_list(agents, "before_nodes")
    after_nodes = required_mapping_string_list(agents, "after_nodes")
    if before_nodes is None:
        failures.append(f"{label} agents.before_nodes is missing or not a non-empty string list")
    if after_nodes is None:
        failures.append(f"{label} agents.after_nodes is missing or not a non-empty string list")
    if before_nodes is not None and len(set(before_nodes)) != len(before_nodes):
        failures.append(f"{label} agents.before_nodes contains duplicate nodes")
    if after_nodes is not None and len(set(after_nodes)) != len(after_nodes):
        failures.append(f"{label} agents.after_nodes contains duplicate nodes")
    if (
        before_nodes is not None
        and agent_counts.get("before_total") is not None
        and len(before_nodes) != agent_counts["before_total"]
    ):
        failures.append(f"{label} agents.before_nodes count={len(before_nodes)}, want before_total={agent_counts['before_total']}")
    if (
        after_nodes is not None
        and agent_counts.get("after_total") is not None
        and len(after_nodes) != agent_counts["after_total"]
    ):
        failures.append(f"{label} agents.after_nodes count={len(after_nodes)}, want after_total={agent_counts['after_total']}")
    if before_nodes is not None and after_nodes is not None and set(before_nodes) != set(after_nodes):
        failures.append(
            f"{label} agent node set changed during overhead window: "
            f"before={sorted(before_nodes)!r}, after={sorted(after_nodes)!r}",
        )

    by_node = agents.get("by_node")
    if not isinstance(by_node, dict) or not by_node:
        failures.append(f"{label} agents.by_node is empty")
    else:
        if agent_counts.get("after_total") is not None and len(by_node) != agent_counts["after_total"]:
            failures.append(f"{label} agents.by_node count={len(by_node)}, want after_total={agent_counts['after_total']}")
        if after_nodes is not None and set(by_node) != set(after_nodes):
            failures.append(
                f"{label} agents.by_node nodes do not match after_nodes: "
                f"by_node={sorted(by_node)!r}, after_nodes={sorted(after_nodes)!r}",
            )
        connected_nodes: set[str] = set()
        for node, detail in by_node.items():
            if not isinstance(detail, dict):
                failures.append(f"{label} agent {node} detail is not an object")
                continue
            connected = detail.get("connected")
            if not isinstance(connected, bool):
                failures.append(f"{label} agent {node} connected is not boolean")
            elif connected:
                connected_nodes.add(node)
            for section, keys in (("delta", DELTA_KEYS), ("rates", RATE_KEYS)):
                values = detail.get(section)
                if not isinstance(values, dict):
                    failures.append(f"{label} agent {node} {section} is not an object")
                    continue
                for key in keys:
                    value = required_mapping_number(values, key)
                    if value is None:
                        failures.append(f"{label} agent {node} {section}.{key} is missing or not numeric")
                    elif value < 0:
                        failures.append(f"{label} agent {node} {section}.{key}={values.get(key)}, want >= 0")
        if (
            agent_counts.get("after_connected") is not None
            and len(connected_nodes) != agent_counts["after_connected"]
        ):
            failures.append(
                f"{label} agents.by_node connected count={len(connected_nodes)}, "
                f"want after_connected={agent_counts['after_connected']}",
            )

    server_delta = summary.get("server_delta")
    if not isinstance(server_delta, dict):
        failures.append(f"{label} server_delta is missing")
        server_delta = {}
    for key in SERVER_DELTA_KEYS:
        value = required_mapping_number(server_delta, key)
        if value is None:
            failures.append(f"{label} server_delta.{key} is missing or not numeric")
        elif value < 0:
            failures.append(f"{label} server_delta.{key}={server_delta.get(key)}, want >= 0")


def add_resource_sample_failures(label: str, summary: dict[str, Any], failures: list[str]) -> None:
    expected_agent_count = None
    expected_agent_nodes = None
    agents = summary.get("agents")
    if isinstance(agents, dict):
        explicit_expected = required_mapping_int(summary, "expected_connected_agents")
        expected_agent_count = explicit_expected or required_mapping_int(agents, "after_total")
        by_node = agents.get("by_node")
        if explicit_expected is not None and isinstance(by_node, dict):
            expected_agent_nodes = {
                str(node)
                for node, detail in by_node.items()
                if isinstance(detail, dict) and detail.get("connected") is True
            }
        else:
            after_nodes = required_mapping_string_list(agents, "after_nodes")
            if after_nodes is not None:
                expected_agent_nodes = set(after_nodes)

    resources = summary.get("resources")
    if not isinstance(resources, dict):
        failures.append(f"{label} resources is missing")
        return

    after = resources.get("after")
    if not isinstance(after, dict) or after.get("available") is not True:
        failures.append(f"{label} resources.after is unavailable")
        return

    pods = after.get("pods")
    if not isinstance(pods, dict) or not pods:
        failures.append(f"{label} resources.after.pods is empty")
        return

    seen_roles: set[str] = set()
    role_counts = {"agent": 0, "server": 0}
    agent_nodes: set[str] = set()
    for pod_name, pod in pods.items():
        if not isinstance(pod, dict):
            failures.append(f"{label} resources.after.pods.{pod_name} is not an object")
            continue
        role = pod.get("role")
        if role not in ("agent", "server"):
            continue
        seen_roles.add(role)
        role_counts[role] += 1
        if role == "agent":
            node_name = pod.get("node_name")
            if not isinstance(node_name, str) or not node_name:
                failures.append(f"{label} resources.after.pods.{pod_name}.node_name is missing")
            else:
                agent_nodes.add(node_name)
        for metric in ("cpu_millicores", "memory_mib"):
            value = number(pod.get(metric))
            if value is None:
                failures.append(f"{label} resources.after.pods.{pod_name}.{metric} is missing or not numeric")
            elif value < 0:
                failures.append(f"{label} resources.after.pods.{pod_name}.{metric}={pod.get(metric)}, want >= 0")

    for role in ("agent", "server"):
        if role not in seen_roles:
            failures.append(f"{label} resources.after.pods has no {role} sample")
    if (
        expected_agent_count is not None
        and expected_agent_count > 0
        and "agent" in seen_roles
        and role_counts["agent"] != expected_agent_count
    ):
        expected_label = "expected_connected_agents" if required_mapping_int(summary, "expected_connected_agents") else "after_total"
        failures.append(
            f"{label} resources.after.pods agent sample count={role_counts['agent']}, "
            f"want {expected_label}={expected_agent_count}",
        )
    if expected_agent_nodes is not None and agent_nodes and agent_nodes != expected_agent_nodes:
        expected_label = "connected agent nodes" if required_mapping_int(summary, "expected_connected_agents") else "after_nodes"
        failures.append(
            f"{label} resources.after.pods agent node set={sorted(agent_nodes)!r}, "
            f"want {expected_label}={sorted(expected_agent_nodes)!r}",
        )


def after_total(summary: dict[str, Any]) -> int | None:
    agents = summary.get("agents")
    if not isinstance(agents, dict):
        return None
    value = required_mapping_int(agents, "after_total")
    if value is None or value <= 0:
        return None
    return value


def expected_connected_agents(summary: dict[str, Any]) -> int | None:
    value = required_mapping_int(summary, "expected_connected_agents")
    if value is not None and value > 0:
        return value
    return after_total(summary)


def connected_agent_node_set(summary: dict[str, Any]) -> set[str] | None:
    agents = summary.get("agents")
    if not isinstance(agents, dict):
        return None
    by_node = agents.get("by_node")
    if not isinstance(by_node, dict) or not by_node:
        return None
    return {
        str(node)
        for node, detail in by_node.items()
        if isinstance(detail, dict) and detail.get("connected") is True
    }


def agent_node_set(summary: dict[str, Any]) -> set[str] | None:
    agents = summary.get("agents")
    if not isinstance(agents, dict):
        return None
    after_nodes = required_mapping_string_list(agents, "after_nodes")
    if after_nodes is not None:
        return set(after_nodes)
    by_node = agents.get("by_node")
    if not isinstance(by_node, dict) or not by_node:
        return None
    return {str(node) for node in by_node}


def check_resource_threshold(
    resources: dict[str, dict[str, float | str | None]],
    key: str,
    limit: float | None,
    failures: list[str],
) -> None:
    if limit is None:
        return
    delta = resources.get(key, {}).get("delta")
    if delta is None:
        failures.append(f"resource {key}.delta is unavailable")
        return
    if delta > limit:
        failures.append(f"resource {key}.delta={delta:.3f}, want <= {limit:.3f}")


def add_positive_traffic_failures(
    label: str,
    deltas: dict[str, float],
    rates: dict[str, float],
    failures: list[str],
) -> None:
    for key in POSITIVE_DELTA_KEYS:
        if deltas.get(key, 0.0) <= 0:
            failures.append(f"{label} aggregate delta.{key} is not positive")
    for key in POSITIVE_RATE_KEYS:
        if rates.get(key, 0.0) <= 0:
            failures.append(f"{label} aggregate rates.{key} is not positive")


def build_report(args: argparse.Namespace, baseline: dict[str, Any], candidate: dict[str, Any]) -> dict[str, Any]:
    failures: list[str] = []
    add_verdict_failures("baseline", baseline, failures)
    add_verdict_failures("candidate", candidate, failures)
    add_summary_schema_failures("baseline", baseline, failures)
    add_summary_schema_failures("candidate", candidate, failures)
    add_resource_sample_failures("baseline", baseline, failures)
    add_resource_sample_failures("candidate", candidate, failures)

    baseline_protocol = baseline.get("protocol")
    candidate_protocol = candidate.get("protocol")
    if isinstance(baseline_protocol, str):
        add_supported_protocol_failures("baseline", baseline_protocol, failures)
    if isinstance(candidate_protocol, str):
        add_supported_protocol_failures("candidate", candidate_protocol, failures)

    expected_baseline_protocol = add_supported_protocol_failures(
        "baseline",
        args.baseline_protocol,
        failures,
        expected=True,
    )
    expected_candidate_protocol = add_supported_protocol_failures(
        "candidate",
        args.candidate_protocol,
        failures,
        expected=True,
    )

    if expected_baseline_protocol and baseline_protocol != expected_baseline_protocol:
        failures.append(
            f"baseline protocol={baseline_protocol!r}, want {expected_protocol_text(args.baseline_protocol)}",
        )
    if expected_candidate_protocol and candidate_protocol != expected_candidate_protocol:
        failures.append(
            f"candidate protocol={candidate_protocol!r}, want {expected_protocol_text(args.candidate_protocol)}",
        )

    baseline_duration = duration_seconds(baseline)
    candidate_duration = duration_seconds(candidate)
    if baseline_duration is None:
        failures.append("baseline duration_seconds is not positive")
    if candidate_duration is None:
        failures.append("candidate duration_seconds is not positive")
    if baseline_duration is not None and candidate_duration is not None and baseline_duration != candidate_duration:
        failures.append(
            f"duration_seconds mismatch: baseline={baseline_duration:g}, candidate={candidate_duration:g}",
        )
    baseline_after_total = after_total(baseline)
    candidate_after_total = after_total(candidate)
    if (
        baseline_after_total is not None
        and candidate_after_total is not None
        and baseline_after_total != candidate_after_total
    ):
        failures.append(f"agent after_total mismatch: baseline={baseline_after_total}, candidate={candidate_after_total}")
    baseline_expected_connected = expected_connected_agents(baseline)
    candidate_expected_connected = expected_connected_agents(candidate)
    if (
        baseline_expected_connected is not None
        and candidate_expected_connected is not None
        and baseline_expected_connected != candidate_expected_connected
    ):
        failures.append(
            "expected connected agent count mismatch: "
            f"baseline={baseline_expected_connected}, candidate={candidate_expected_connected}",
        )
    baseline_nodes = agent_node_set(baseline)
    candidate_nodes = agent_node_set(candidate)
    if baseline_nodes is not None and candidate_nodes is not None and baseline_nodes != candidate_nodes:
        failures.append(
            "agent node set mismatch: "
            f"baseline={sorted(baseline_nodes)!r}, candidate={sorted(candidate_nodes)!r}",
        )
    baseline_connected_nodes = connected_agent_node_set(baseline)
    candidate_connected_nodes = connected_agent_node_set(candidate)
    if (
        baseline_connected_nodes is not None
        and candidate_connected_nodes is not None
        and baseline_connected_nodes != candidate_connected_nodes
    ):
        failures.append(
            "connected agent node set mismatch: "
            f"baseline={sorted(baseline_connected_nodes)!r}, candidate={sorted(candidate_connected_nodes)!r}",
        )
    baseline_max_drop_delta = required_mapping_number(baseline, "max_drop_delta")
    candidate_max_drop_delta = required_mapping_number(candidate, "max_drop_delta")
    if (
        baseline_max_drop_delta is not None
        and candidate_max_drop_delta is not None
        and baseline_max_drop_delta != candidate_max_drop_delta
    ):
        failures.append(
            f"max_drop_delta mismatch: baseline={baseline_max_drop_delta:g}, candidate={candidate_max_drop_delta:g}",
        )

    resources = resource_comparison(baseline, candidate)
    check_resource_threshold(resources, "agent_cpu_millicores", args.max_agent_cpu_delta_millicores, failures)
    check_resource_threshold(resources, "agent_memory_mib", args.max_agent_memory_delta_mib, failures)
    check_resource_threshold(resources, "server_cpu_millicores", args.max_server_cpu_delta_millicores, failures)
    check_resource_threshold(resources, "server_memory_mib", args.max_server_memory_delta_mib, failures)

    baseline_rates = summed_agent_values(baseline, "rates", RATE_KEYS)
    candidate_rates = summed_agent_values(candidate, "rates", RATE_KEYS)
    baseline_deltas = summed_agent_values(baseline, "delta", DELTA_KEYS)
    candidate_deltas = summed_agent_values(candidate, "delta", DELTA_KEYS)
    add_positive_traffic_failures("baseline", baseline_deltas, baseline_rates, failures)
    add_positive_traffic_failures("candidate", candidate_deltas, candidate_rates, failures)

    return {
        "baseline_protocol": baseline.get("protocol"),
        "candidate_protocol": candidate.get("protocol"),
        "baseline_duration_seconds": baseline_duration,
        "candidate_duration_seconds": candidate_duration,
        "expected_connected_agents": {
            "baseline": baseline_expected_connected,
            "candidate": candidate_expected_connected,
        },
        "max_drop_delta": compared_values(
            {"max_drop_delta": baseline_max_drop_delta or 0.0},
            {"max_drop_delta": candidate_max_drop_delta or 0.0},
        ),
        "resources": resources,
        "agent_rates_per_sec": compared_values(baseline_rates, candidate_rates),
        "agent_counter_deltas": compared_values(baseline_deltas, candidate_deltas),
        "server_delta": compared_values(server_delta_values(baseline), server_delta_values(candidate)),
        "baseline_verdict": baseline.get("verdict"),
        "candidate_verdict": candidate.get("verdict"),
        "failures": failures,
    }


def main() -> int:
    args = parse_args()
    baseline = read_overhead_summary(args.baseline)
    candidate = read_overhead_summary(args.candidate)
    report = build_report(args, baseline, candidate)

    if report["failures"]:
        print("[overhead-compare] FAIL", file=sys.stderr)
        print(json.dumps(report, indent=2, sort_keys=True))
        return 1

    print("[overhead-compare] PASS")
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
