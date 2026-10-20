"""Read-only validation of observation/result separation in API evidence.

Diagnostics contain positions and reasons, never event bodies or resource values.
No counter equality is inferred across separately sampled API windows.
"""

import math


VERSION = 1
SUMMARY_LIMIT = 64
SOURCE = "protocol_observation"


def _count(value, positive=False):
    return type(value) is int and (1 if positive else 0) <= value <= 2**63 - 1


def _number(value):
    if type(value) not in (int, float):
        return False
    try:
        return math.isfinite(value) and value >= 0
    except OverflowError:
        return False


def _labels(value, nonempty=True):
    return (
        isinstance(value, list)
        and (bool(value) or not nonempty)
        and all(isinstance(label, str) and bool(label) for label in value)
        and len(value) == len(set(value))
    )


def _event_error(event):
    if not isinstance(event, dict):
        return "event is not an object"
    result = event.get("semantic_result", 0)
    if event.get("semantic_protocol") or "semantic_result" in event:
        if type(result) is not int or result not in (0, 1, 2, 3):
            return "invalid semantic_result"
    if event.get("semantic_status") == "OBSERVED" and result != 3:
        return "OBSERVED status is not an observation result"
    if result != 3:
        return None
    if not isinstance(event.get("semantic_protocol"), str) or not event["semantic_protocol"]:
        return "observation has no semantic protocol"
    if event.get("semantic_status") != "OBSERVED":
        return "observation claims a completed status"
    code = event.get("semantic_status_code", 0)
    if type(code) is not int or code != 0:
        return "observation claims a status code"
    for key in ("latency_ms", "latency_ns"):
        value = event.get(key, 0)
        if not _number(value) or value != 0:
            return "observation claims latency"
    for key in ("http_method", "http_path", "http_content_type", "grpc_path"):
        if event.get(key, "") != "":
            return "observation contains HTTP/gRPC completion metadata"
    for key in ("http_status", "grpc_stream_id"):
        if type(event.get(key, 0)) is not int or event.get(key, 0) != 0:
            return "observation contains HTTP/gRPC completion metadata"
    if "grpc_status" in event and (type(event["grpc_status"]) is not int or event["grpc_status"] != -1):
        return "observation claims gRPC status"
    attrs = event.get("semantic_attributes", {})
    if not isinstance(attrs, dict) or "status" in attrs or "status_code" in attrs:
        return "observation contains completion status attributes"
    return None


def _edge_error(edge):
    if not isinstance(edge, dict):
        return "edge is not an object"
    sources = edge.get("observation_sources", [])
    claims_observation = (
        "observed_count" in edge or edge.get("kind") == SOURCE
        or isinstance(sources, list) and SOURCE in sources
    )
    if not claims_observation:
        return None
    observed = edge.get("observed_count")
    if not _count(observed, positive=True):
        return "invalid observed_count"
    protocols = edge.get("protocols")
    if not _labels(protocols) or not _labels(sources) or SOURCE not in sources:
        return "missing or invalid observation protocols/sources"
    by_protocol = edge.get("observed_protocol_counts")
    if not isinstance(by_protocol, dict) or not by_protocol:
        return "missing observed_protocol_counts"
    if any(protocol not in protocols or protocol == "tcp" or not _count(count, positive=True)
           for protocol, count in by_protocol.items()):
        return "invalid observed_protocol_counts"
    if sum(by_protocol.values()) != observed:
        return "observed protocol counts do not match observed_count"
    if type(edge.get("observation_summary_limit")) is not int or edge["observation_summary_limit"] != SUMMARY_LIMIT:
        return "invalid observation summary limit"
    summaries = edge.get("observation_summaries")
    if not isinstance(summaries, list) or not 0 < len(summaries) <= SUMMARY_LIMIT:
        return "missing or oversized observation summaries"
    keys, summary_counts = set(), {}
    for summary in summaries:
        if not isinstance(summary, dict) or set(summary) != {"protocol", "operation", "resource", "count"}:
            return "invalid observation summary shape"
        if any(not isinstance(summary[key], str) or not 0 < len(summary[key]) <= 259 for key in ("protocol", "operation", "resource")):
            return "invalid observation summary identity"
        key = (summary["protocol"], summary["operation"], summary["resource"])
        count = summary["count"]
        if key in keys or summary["protocol"] not in by_protocol or not _count(count, positive=True):
            return "duplicate or invalid observation summary"
        keys.add(key)
        summary_counts[key[0]] = summary_counts.get(key[0], 0) + count
    truncated = edge.get("observation_summaries_truncated", False)
    if type(truncated) is not bool:
        return "invalid observation truncation flag"
    if any(count > by_protocol[protocol] for protocol, count in summary_counts.items()):
        return "observation summaries exceed protocol counts"
    if not truncated and summary_counts != by_protocol:
        return "untruncated observation summaries lost counts"
    if not _count(edge.get("last_seen"), positive=True):
        return "observation is missing last_seen"
    total, success, error = (edge.get(key) for key in ("total", "success", "error"))
    if not all(_count(count) for count in (total, success, error)) or success + error > total:
        return "invalid confirmed result counters"
    if edge.get("semantic_count") != total or type(edge.get("semantic_count")) is not int:
        return "semantic_count does not match confirmed results"
    for key in ("success_rate", "avg_latency_ms"):
        if not _number(edge.get(key)):
            return "invalid confirmed result metrics"
    tcp = edge.get("tcp_hint_count")
    if not _count(tcp) or tcp > 1 or bool(tcp) != ("conn_hint" in sources) or bool(tcp) != ("tcp" in protocols):
        return "invalid merged TCP observation"
    if edge.get("observed_by") != ("both" if tcp else "metrics" if total else SOURCE):
        return "invalid observation provenance"
    if total == 0:
        if edge.get("kind") != SOURCE or edge.get("observed_only") is not True or edge.get("has_semantic_metrics") is not False or "metrics" in sources:
            return "observation-only edge is classified as a metric"
        if any(edge.get(key, 0) != 0 for key in ("method_count", "success_rate", "avg_latency_ms")):
            return "observation-only edge claims methods/rate/latency"
        if type(edge.get("method_count")) is not int or edge.get("method_count") != 0:
            return "invalid observation method_count"
        if edge.get("confirmed_protocols") or edge.get("method_keys_truncated", False) is not False:
            return "observation-only edge claims confirmed method detail"
    else:
        if edge.get("kind") != "traffic_metric" or edge.get("observed_only") is not False or edge.get("has_semantic_metrics") is not True or "metrics" not in sources:
            return "mixed observation/result edge has invalid classification"
        confirmed = edge.get("confirmed_protocols")
        if not _labels(confirmed) or any(protocol not in protocols or protocol == "tcp" for protocol in confirmed):
            return "mixed edge is missing confirmed protocols"
        if not math.isclose(edge["success_rate"], success / total * 100, abs_tol=1e-9):
            return "mixed edge success rate includes observations"
    return None


def _violations(records, validate, scope, limit):
    if type(limit) is not int or limit < 1:
        raise ValueError("limit must be a positive integer")
    if not isinstance(records, list):
        return [{"scope": scope, "reason": "records are not a list"}]
    errors = []
    for index, record in enumerate(records):
        reason = validate(record)
        if reason:
            errors.append({"scope": scope, "index": index, "reason": reason})
            if len(errors) >= limit:
                break
    return errors


def event_violations(events, limit=5):
    return _violations(events, _event_error, "event", limit)


def edge_violations(edges, limit=5):
    return _violations(edges, _edge_error, "edge", limit)


def observation_counts(events, edges):
    """Presence evidence, not equality across independently queried windows."""
    event_counts, edge_counts = {}, {}
    for event in events:
        if not isinstance(event, dict) or type(event.get("semantic_result")) is not int or event["semantic_result"] != 3:
            continue
        protocol = event.get("semantic_protocol")
        if isinstance(protocol, str) and protocol:
            event_counts[protocol] = event_counts.get(protocol, 0) + 1
    for edge in edges:
        if not isinstance(edge, dict) or not isinstance(edge.get("observed_protocol_counts"), dict):
            continue
        for protocol, count in edge["observed_protocol_counts"].items():
            if isinstance(protocol, str) and protocol and _count(count, positive=True):
                edge_counts[protocol] = edge_counts.get(protocol, 0) + 1
    return event_counts, edge_counts
