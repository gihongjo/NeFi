#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
LOCAL_PORT="${NEFI_LATENCY_SCHEMA_LOCAL_PORT:-18088}"
WAIT_SECONDS="${NEFI_LATENCY_SCHEMA_WAIT_SECONDS:-45}"

pf_log="${TMPDIR:-/tmp}/nefi-latency-schema-port-forward.$$"
pf_pid=""

cleanup() {
  if [ -n "$pf_pid" ] && kill -0 "$pf_pid" >/dev/null 2>&1; then
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$pf_log"
}
trap cleanup EXIT INT TERM

echo "[latency-schema] checking nefi-server service in namespace ${NEFI_NAMESPACE}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get svc nefi-server >/dev/null

echo "[latency-schema] starting port-forward localhost:${LOCAL_PORT} -> svc/nefi-server:8080"
"$KUBECTL" -n "$NEFI_NAMESPACE" port-forward svc/nefi-server "${LOCAL_PORT}:8080" >"$pf_log" 2>&1 &
pf_pid="$!"

ready=0
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthz" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$pf_pid" >/dev/null 2>&1; then
    echo "[latency-schema] port-forward exited early" >&2
    cat "$pf_log" >&2 || true
    exit 1
  fi
  sleep 1
done

if [ "$ready" -ne 1 ]; then
  echo "[latency-schema] port-forward did not become ready" >&2
  cat "$pf_log" >&2 || true
  exit 1
fi

python3 - "$LOCAL_PORT" "$DEMO_NAMESPACE" "$WAIT_SECONDS" <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

port, demo_ns, wait_seconds = sys.argv[1], sys.argv[2], int(sys.argv[3])
base = f"http://127.0.0.1:{port}"
deadline = time.time() + wait_seconds
required_latency_fields = ("avg_latency_ms", "p50_ms", "p95_ms", "p99_ms")


def fetch(path, params):
    query = urllib.parse.urlencode(params)
    with urllib.request.urlopen(f"{base}{path}?{query}", timeout=5) as res:
        return json.loads(res.read().decode("utf-8"))


def positive_number(value):
    try:
        return float(value) > 0
    except (TypeError, ValueError):
        return False


def semantic_protocols(edge):
    return [protocol for protocol in edge.get("protocols") or [] if protocol != "tcp"]


def latency_field_failures(detail):
    failures = []
    for field in required_latency_fields:
        if field not in detail:
            failures.append(f"{field}=missing")
            continue
        if detail.get(field) is None:
            failures.append(f"{field}=null")
            continue
        if not positive_number(detail.get(field)):
            failures.append(f"{field}={detail.get(field)!r}")
    return failures


last_error = ""
while time.time() < deadline:
    try:
        topology = fetch("/api/v1/topology", {"namespace": demo_ns, "window": 300})
        edges = topology.get("edges") or []
        for edge in edges:
            if not edge.get("has_semantic_metrics") or (edge.get("semantic_count") or 0) <= 0:
                continue
            if (edge.get("method_count") or 0) <= 0:
                continue
            for protocol in semantic_protocols(edge):
                detail = fetch(
                    "/api/v1/topology/edge/latency",
                    {
                        "src": edge.get("source", ""),
                        "dst": edge.get("target", ""),
                        "window": 300,
                        "protocol": protocol,
                    },
                )
                if (detail.get("sample_count") or 0) <= 0:
                    continue
                failures = latency_field_failures(detail)
                if failures:
                    print(
                        "[latency-schema] FAIL: edge latency detail lacks current summary schema "
                        f"protocol={protocol} src={edge.get('source')} dst={edge.get('target')} "
                        f"failures={','.join(failures)}",
                        file=sys.stderr,
                    )
                    print(json.dumps({
                        "kind": "latency_schema_check",
                        "status": "fail",
                        "protocol": protocol,
                        "src": edge.get("source"),
                        "dst": edge.get("target"),
                        "sample_count": detail.get("sample_count"),
                        "avg_latency_ms": detail.get("avg_latency_ms"),
                        "p50_ms": detail.get("p50_ms"),
                        "p95_ms": detail.get("p95_ms"),
                        "p99_ms": detail.get("p99_ms"),
                    }, sort_keys=True))
                    sys.exit(1)
                print(
                    "[latency-schema] PASS: edge latency detail exposes avg/p50/p95/p99 "
                    f"protocol={protocol} src={edge.get('source')} dst={edge.get('target')}"
                )
                print(json.dumps({
                    "kind": "latency_schema_check",
                    "status": "pass",
                    "protocol": protocol,
                    "src": edge.get("source"),
                    "dst": edge.get("target"),
                    "sample_count": detail.get("sample_count"),
                    "avg_latency_ms": detail.get("avg_latency_ms"),
                    "p50_ms": detail.get("p50_ms"),
                    "p95_ms": detail.get("p95_ms"),
                    "p99_ms": detail.get("p99_ms"),
                }, sort_keys=True))
                sys.exit(0)
        last_error = "no semantic edge with latency samples found"
    except Exception as exc:
        last_error = str(exc)
    time.sleep(2)

print(f"[latency-schema] FAIL: {last_error}", file=sys.stderr)
sys.exit(1)
PY
