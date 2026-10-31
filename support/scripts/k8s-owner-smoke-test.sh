#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
OWNER_DEMO_NAMESPACE="${OWNER_DEMO_NAMESPACE:-nefi-owner-demo}"
LOCAL_PORT="${NEFI_OWNER_SMOKE_LOCAL_PORT:-18082}"
WAIT_SECONDS="${NEFI_OWNER_SMOKE_WAIT_SECONDS:-180}"
OUTPUT="${NEFI_OWNER_SMOKE_OUTPUT:-full}"

case "$OUTPUT" in
  full|summary)
    ;;
  *)
    echo "[owner-smoke] NEFI_OWNER_SMOKE_OUTPUT must be full or summary, got: ${OUTPUT}" >&2
    exit 2
    ;;
esac

pf_log="${TMPDIR:-/tmp}/nefi-owner-port-forward.$$"
pf_pid=""

cleanup() {
  if [ -n "$pf_pid" ] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$pf_log"
}
trap cleanup EXIT INT TERM

echo "[owner-smoke] checking nefi-server service in namespace ${NEFI_NAMESPACE}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null

echo "[owner-smoke] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[owner-smoke] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null

python3 - "$LOCAL_PORT" "$OWNER_DEMO_NAMESPACE" "$WAIT_SECONDS" "$OUTPUT" <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

port = sys.argv[1]
namespace = sys.argv[2]
wait_seconds = int(sys.argv[3])
output = sys.argv[4]
base = f"http://127.0.0.1:{port}"
deadline = time.time() + wait_seconds

if output not in ("full", "summary"):
    print(
        f"[owner-smoke] FAIL: NEFI_OWNER_SMOKE_OUTPUT must be full or summary, got {output!r}",
        file=sys.stderr,
    )
    sys.exit(2)


def fetch(path, params):
    query = urllib.parse.urlencode(params)
    with urllib.request.urlopen(f"{base}{path}?{query}", timeout=5) as res:
        return json.loads(res.read().decode("utf-8"))


def protocols(edge):
    return set(edge.get("protocols") or [])


def sources(edge):
    return set(edge.get("observation_sources") or [])


def has_http_semantic(edge):
    return (
        edge.get("kind") == "traffic_metric"
        and edge.get("source_type") == "workload"
        and "http" in protocols(edge)
        and "metrics" in sources(edge)
        and bool(edge.get("has_semantic_metrics"))
        and (edge.get("semantic_count") or 0) > 0
        and (edge.get("method_count") or 0) > 0
        and (edge.get("total") or 0) > 0
    )


def edge_summary(edge):
    if not edge:
        return None
    keys = (
        "source",
        "target",
        "source_type",
        "target_type",
        "kind",
        "protocols",
        "observation_sources",
        "total",
        "semantic_count",
        "method_count",
        "tcp_hint_count",
        "success_rate",
    )
    return {key: edge.get(key) for key in keys if edge.get(key) not in (None, "", [], {})}


def node_summary(node):
    if not node:
        return None
    keys = ("id", "namespace", "display_name", "type", "workload_kind")
    return {key: node.get(key) for key in keys if node.get(key) not in (None, "")}


def summarize(last):
    return {
        "node_count": last.get("node_count", 0),
        "edge_count": last.get("edge_count", 0),
        "node_kind_ok": last.get("node_kind_ok", {}),
        "traffic_sources_ok": last.get("traffic_sources_ok", {}),
        "traffic_targets_ok": last.get("traffic_targets_ok", {}),
        "service_backend_ok": last.get("service_backend_ok", {}),
        "heuristic_leaks": last.get("heuristic_leaks", []),
        "unexpected_namespaces": last.get("unexpected_namespaces", []),
        "sample_nodes": last.get("sample_nodes", [])[:8],
        "sample_edges": last.get("sample_edges", [])[:8],
    }


def print_result(last):
    if output == "summary":
        print(json.dumps(summarize(last), indent=2, sort_keys=True))
    else:
        print(json.dumps(last, indent=2, sort_keys=True))


expected_kinds = {
    f"{namespace}/owner-target": "Deployment",
    f"{namespace}/owner-deploy": "Deployment",
    f"{namespace}/owner-stateful": "StatefulSet",
    f"{namespace}/owner-daemon": "DaemonSet",
    f"{namespace}/owner-job": "Job",
    f"{namespace}/owner-shortjob": "Job",
    f"{namespace}/owner-standalone": "Pod",
}
traffic_sources = [
    f"{namespace}/owner-deploy",
    f"{namespace}/owner-stateful",
    f"{namespace}/owner-daemon",
    f"{namespace}/owner-standalone",
    f"{namespace}/owner-shortjob",
]
traffic_targets = {
    f"{namespace}/owner-target",
    f"service/{namespace}/owner-target",
}
required_target_edges = {
    f"{namespace}/owner-job": {
        f"{namespace}/owner-job",
        f"service/{namespace}/owner-job",
    },
}
required_service_backends = {
    f"service/{namespace}/owner-target": f"{namespace}/owner-target",
    f"service/{namespace}/owner-job": f"{namespace}/owner-job",
}
leak_prefixes = (
    f"{namespace}/owner-job-",
    f"{namespace}/owner-shortjob-",
    f"{namespace}/owner-daemon-",
)

last = {}
while time.time() < deadline:
    topology = fetch(
        "/api/v1/topology",
        {"namespace": namespace, "limit": 50000, "window": 300},
    )
    nodes = topology.get("nodes") or []
    edges = topology.get("edges") or []
    node_by_id = {node.get("id"): node for node in nodes}

    node_kind_ok = {
        node_id: node_by_id.get(node_id, {}).get("workload_kind") == kind
        for node_id, kind in expected_kinds.items()
    }

    source_edge = {}
    for source in traffic_sources:
        source_edge[source] = next(
            (
                edge
                for edge in edges
                if edge.get("source") == source
                and edge.get("target") in traffic_targets
                and has_http_semantic(edge)
            ),
            None,
        )
    traffic_sources_ok = {source: bool(edge) for source, edge in source_edge.items()}

    target_edge = {}
    for target, target_ids in required_target_edges.items():
        target_edge[target] = next(
            (
                edge
                for edge in edges
                if edge.get("target") in target_ids
                and edge.get("source") != target
                and has_http_semantic(edge)
            ),
            None,
        )
    traffic_targets_ok = {target: bool(edge) for target, edge in target_edge.items()}

    service_backend = {}
    for source, target in required_service_backends.items():
        service_backend[source] = next(
            (
                edge
                for edge in edges
                if edge.get("source") == source
                and edge.get("target") == target
                and edge.get("kind") == "service_backend"
                and edge.get("observed_by") == "service_backend"
                and edge.get("target_type") == "workload"
                and bool(edge.get("observed_only"))
            ),
            None,
        )
    service_backend_ok = {source: bool(edge) for source, edge in service_backend.items()}

    heuristic_leaks = sorted(
        node.get("id")
        for node in nodes
        if any((node.get("id") or "").startswith(prefix) for prefix in leak_prefixes)
    )
    unexpected_namespaces = sorted(
        {
            node.get("namespace")
            for node in nodes
            if node.get("namespace") and node.get("namespace") != namespace
        }
    )

    last = {
        "node_count": len(nodes),
        "edge_count": len(edges),
        "node_kind_ok": node_kind_ok,
        "traffic_sources_ok": traffic_sources_ok,
        "traffic_targets_ok": traffic_targets_ok,
        "service_backend_ok": service_backend_ok,
        "heuristic_leaks": heuristic_leaks,
        "unexpected_namespaces": unexpected_namespaces,
        "expected_nodes": {node_id: node_summary(node_by_id.get(node_id)) for node_id in expected_kinds},
        "traffic_edges": {source: edge_summary(edge) for source, edge in source_edge.items()},
        "target_edges": {target: edge_summary(edge) for target, edge in target_edge.items()},
        "service_backend_edges": {source: edge_summary(edge) for source, edge in service_backend.items()},
        "sample_nodes": [node_summary(node) for node in nodes[:20]],
        "sample_edges": [edge_summary(edge) for edge in edges[:20]],
    }

    if (
        all(node_kind_ok.values())
        and all(traffic_sources_ok.values())
        and all(traffic_targets_ok.values())
        and all(service_backend_ok.values())
        and not heuristic_leaks
        and not unexpected_namespaces
    ):
        print("[owner-smoke] PASS")
        print_result(last)
        sys.exit(0)

    time.sleep(5)

print("[owner-smoke] FAIL: expected ownerReference workload names/kinds, source/target HTTP semantic edges, service backend edges, and no heuristic owner leaks")
print(json.dumps(last, indent=2, sort_keys=True))
sys.exit(1)
PY
