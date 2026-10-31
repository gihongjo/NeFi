#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

require_invalid_output_mode() {
  local name="$1"
  local expected="$2"
  shift 2
  local out="$tmp_dir/${name}.out"

  if "$@" >"$out" 2>&1; then
    echo "[ci] expected ${name} to reject invalid output mode" >&2
    exit 1
  fi
  grep -Fq "$expected" "$out"
}

bash -n \
  support/scripts/k8s-demo-protocol-validate.sh \
  support/scripts/k8s-demo-protocol-gated-validate.sh \
  support/scripts/k8s-latency-schema-check.sh \
  support/scripts/k8s-demo-protocol-toggle.sh \
  support/scripts/k8s-smoke-test.sh \
  support/scripts/k8s-ipv6-loopback-smoke.sh \
  support/scripts/k8s-owner-smoke-test.sh \
  support/scripts/k8s-overhead-check.sh \
  support/scripts/k8s-demo-openssl-http-validate.sh \
  support/scripts/k8s-openssl-http-smoke.sh \
  support/scripts/k8s-openssl-redis-smoke.sh \
  support/scripts/k8s-openssl-postgres-smoke.sh \
  support/scripts/k8s-openssl-mysql-smoke.sh \
  support/scripts/k8s-soak-test.sh

support/scripts/ci/test-protocol-gate-check.sh
python3 -B support/scripts/ci/test-soak-restart-check.py
python3 -B support/scripts/ci/test-canary-scope-check.py
python3 -B support/scripts/ci/test-canary-restore-check.py
python3 -B support/scripts/ci/test-agent-memory-snapshot.py

echo "[ci] k8s scripts embedded Python compiles"
python3 - <<'PY'
from pathlib import Path

scripts = [
    "support/scripts/k8s-demo-protocol-validate.sh",
    "support/scripts/k8s-demo-protocol-gated-validate.sh",
    "support/scripts/k8s-latency-schema-check.sh",
    "support/scripts/k8s-demo-protocol-toggle.sh",
    "support/scripts/k8s-smoke-test.sh",
    "support/scripts/k8s-ipv6-loopback-smoke.sh",
    "support/scripts/k8s-owner-smoke-test.sh",
    "support/scripts/k8s-overhead-check.sh",
    "support/scripts/k8s-demo-openssl-http-validate.sh",
    "support/scripts/k8s-openssl-http-smoke.sh",
    "support/scripts/k8s-openssl-redis-smoke.sh",
    "support/scripts/k8s-openssl-postgres-smoke.sh",
    "support/scripts/k8s-openssl-mysql-smoke.sh",
    "support/scripts/k8s-soak-test.sh",
]

for script in scripts:
    text = Path(script).read_text(encoding="utf-8")
    pos = 0
    count = 0
    while True:
        start = text.find("<<'PY'\n", pos)
        if start < 0:
            break
        start += len("<<'PY'\n")
        end = text.find("\nPY\n", start)
        if end < 0:
            raise SystemExit(f"{script}: missing PY terminator")
        count += 1
        compile(text[start:end], f"{script}:embedded-python-{count}", "exec")
        pos = end + len("\nPY\n")
PY

echo "[ci] OpenSSL smoke validates client service ports and server ephemeral ports"
python3 - <<'PY'
import ast
from pathlib import Path

text = Path("support/scripts/k8s-openssl-http-smoke.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-openssl-http-smoke.sh:embedded-python")
wanted_assignments = {
    "target_event_pod_prefix",
    "control_event_pod_prefix",
    "expected_direction",
    "expected_remote_kind",
    "expected_remote_port",
}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(
        isinstance(target, ast.Name) and target.id in wanted_assignments
        for target in node.targets
    ):
        nodes.append(node)
    elif isinstance(node, ast.FunctionDef) and node.name in {
        "target_endpoint_event",
        "target_event",
        "target_grpc_event",
        "control_event",
    }:
        nodes.append(node)

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)


def event_for(capture_side, remote_port, protocol):
    namespace = {"capture_side": capture_side, "demo_ns": "nefi-demo"}
    exec(compile(module, "openssl-http-target-event-test", "exec"), namespace)
    pod = "openssl-http-target-abc" if capture_side == "server" else "openssl-http-client-abc"
    event = {
        "protocol": 13,
        "namespace": "nefi-demo",
        "pod_name": pod,
        "direction": 0 if capture_side == "server" else 1,
        "remote_kind": "workload" if capture_side == "server" else "service",
        "remote_ip": 0x0A000001,
        "remote_port": remote_port,
        "latency_ms": 1.0,
        "fd": 4,
    }
    if protocol == "http":
        event.update({
            "http_method": "GET",
            "http_path": "/tls-target",
            "http_status": 200,
        })
    else:
        event.update({
            "grpc_path": "/grpcbin.GRPCBin/Empty",
            "grpc_status": 0,
            "grpc_stream_id": 1,
        })
    return namespace, event


def target_event_for(capture_side, remote_port, protocol):
    namespace, event = event_for(capture_side, remote_port, protocol)
    predicate = "target_event" if protocol == "http" else "target_grpc_event"
    return namespace[predicate](event)


for protocol in ("http", "grpc"):
    if not target_event_for("server", 49152, protocol):
        raise SystemExit(f"server {protocol} event with a positive ephemeral remote port was rejected")
    if target_event_for("server", 0, protocol):
        raise SystemExit(f"server {protocol} event without a remote port was accepted")
    if not target_event_for("client", 8443, protocol):
        raise SystemExit(f"client {protocol} event with the target service port was rejected")
    if target_event_for("client", 49152, protocol):
        raise SystemExit(f"client {protocol} event with a non-service remote port was accepted")

namespace, target_grpc = event_for("server", 49152, "grpc")
if namespace["control_event"](target_grpc):
    raise SystemExit("target gRPC event was misclassified as control evidence")
control_grpc = dict(
    target_grpc,
    pod_name="openssl-http-control-abc",
    grpc_path="/grpcbin.GRPCBin/Control",
)
if not namespace["control_event"](control_grpc):
    raise SystemExit("control gRPC event was not detected")
PY

echo "[ci] OpenSSL Redis smoke validates completed metadata-only server evidence"
python3 - <<'PY'
import ast
from pathlib import Path

text = Path("support/scripts/k8s-openssl-redis-smoke.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-openssl-redis-smoke.sh:embedded-python")
wanted_assignments = {"target_pod_prefix", "control_pod_prefix", "forbidden_values"}
wanted_functions = {"target_event", "control_event", "metadata_clean"}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(
        isinstance(target, ast.Name) and target.id in wanted_assignments
        for target in node.targets
    ):
        nodes.append(node)
    elif isinstance(node, ast.FunctionDef) and node.name in wanted_functions:
        nodes.append(node)

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {"demo_ns": "nefi-demo", "json": __import__("json")}
exec(compile(module, "openssl-redis-evidence-test", "exec"), namespace)

event = {
    "protocol": 13,
    "namespace": "nefi-demo",
    "pod_name": "openssl-redis-target-abc",
    "direction": 0,
    "remote_kind": "workload",
    "remote_ip": 0x0A000001,
    "remote_port": 49152,
    "fd": 4,
    "semantic_protocol": "redis",
    "semantic_operation": "SET",
    "semantic_resource": "key:len<=32",
    "semantic_status": "OK",
    "semantic_result": 1,
    "semantic_attributes": {"command": "SET", "key_shape": "key:len<=32", "key_count": "1", "status": "OK"},
    "latency_ms": 0.25,
}
if not namespace["target_event"](event):
    raise SystemExit("valid Redis-over-TLS server event was rejected")
if namespace["target_event"](dict(event, direction=1)):
    raise SystemExit("same-direction Redis-over-TLS response evidence was accepted")
if namespace["target_event"](dict(event, semantic_result=0)):
    raise SystemExit("incomplete Redis-over-TLS request evidence was accepted")
if namespace["target_event"](dict(event, semantic_status_code=1)):
    raise SystemExit("error Redis-over-TLS response evidence was accepted as success")
if not namespace["control_event"](dict(event, pod_name="openssl-redis-control-abc")):
    raise SystemExit("control Redis-over-TLS event was not detected")
if not namespace["metadata_clean"]({"events": [event]}):
    raise SystemExit("valid Redis metadata-only event was rejected")
leaky = dict(event, semantic_resource="customer:tenant-12345")
if namespace["metadata_clean"]({"events": [leaky]}):
    raise SystemExit("raw Redis key evidence was accepted")
PY

echo "[ci] OpenSSL PostgreSQL smoke validates completed metadata-only server evidence"
python3 - <<'PY'
import ast
from pathlib import Path

text = Path("support/scripts/k8s-openssl-postgres-smoke.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-openssl-postgres-smoke.sh:embedded-python")
wanted_assignments = {
    "target_pod_prefix",
    "control_pod_prefix",
    "operations",
    "allowed_attributes",
    "forbidden_values",
}
wanted_functions = {"target_event", "control_event", "metadata_clean"}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(
        isinstance(target, ast.Name) and target.id in wanted_assignments
        for target in node.targets
    ):
        nodes.append(node)
    elif isinstance(node, ast.FunctionDef) and node.name in wanted_functions:
        nodes.append(node)

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {"demo_ns": "nefi-demo", "json": __import__("json")}
exec(compile(module, "openssl-postgres-evidence-test", "exec"), namespace)

event = {
    "protocol": 13,
    "namespace": "nefi-demo",
    "pod_name": "openssl-postgres-target-abc",
    "direction": 0,
    "remote_kind": "workload",
    "remote_ip": 0x0A000001,
    "remote_port": 49152,
    "fd": 4,
    "semantic_protocol": "postgresql",
    "semantic_operation": "SELECT",
    "semantic_resource": "query:0123456789abcdef",
    "semantic_status": "OK",
    "semantic_result": 1,
    "semantic_attributes": {
        "operation": "SELECT",
        "command": "QUERY",
        "table": "tls_demo_items",
        "status": "OK",
    },
    "latency_ms": 0.25,
}
if not namespace["target_event"](event):
    raise SystemExit("valid PostgreSQL-over-TLS server event was rejected")
if namespace["target_event"](dict(event, direction=1)):
    raise SystemExit("same-direction PostgreSQL-over-TLS response evidence was accepted")
if namespace["target_event"](dict(event, semantic_result=0)):
    raise SystemExit("incomplete PostgreSQL-over-TLS request evidence was accepted")
if namespace["target_event"](dict(event, semantic_status_code=1)):
    raise SystemExit("error PostgreSQL-over-TLS response evidence was accepted as success")
if not namespace["control_event"](dict(event, pod_name="openssl-postgres-control-abc")):
    raise SystemExit("control PostgreSQL-over-TLS event was not detected")
if not namespace["metadata_clean"]({"events": [event]}):
    raise SystemExit("valid PostgreSQL metadata-only event was rejected")
leaky = dict(event, semantic_resource="SELECT id FROM tls_demo_items WHERE id = 1")
if namespace["metadata_clean"]({"events": [leaky]}):
    raise SystemExit("raw PostgreSQL query evidence was accepted")
PY

echo "[ci] OpenSSL MySQL smoke validates completed metadata-only server evidence"
python3 - <<'PY'
import ast
from pathlib import Path

text = Path("support/scripts/k8s-openssl-mysql-smoke.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-openssl-mysql-smoke.sh:embedded-python")
wanted_assignments = {
    "target_pod_prefix",
    "control_pod_prefix",
    "operations",
    "allowed_attributes",
    "forbidden_values",
}
wanted_functions = {"target_event", "control_event", "metadata_clean"}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(
        isinstance(target, ast.Name) and target.id in wanted_assignments
        for target in node.targets
    ):
        nodes.append(node)
    elif isinstance(node, ast.FunctionDef) and node.name in wanted_functions:
        nodes.append(node)

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {"demo_ns": "nefi-demo", "json": __import__("json")}
exec(compile(module, "openssl-mysql-evidence-test", "exec"), namespace)

event = {
    "protocol": 13,
    "namespace": "nefi-demo",
    "pod_name": "openssl-mysql-target-abc",
    "direction": 0,
    "remote_kind": "workload",
    "remote_ip": 0x0A000001,
    "remote_port": 49152,
    "fd": 4,
    "semantic_protocol": "mysql",
    "semantic_operation": "SELECT",
    "semantic_resource": "query:0123456789abcdef",
    "semantic_status": "OK",
    "semantic_result": 1,
    "semantic_attributes": {
        "operation": "SELECT",
        "command": "COM_QUERY",
        "table": "tls_demo_items",
        "status": "OK",
    },
    "latency_ms": 0.25,
}
if not namespace["target_event"](event):
    raise SystemExit("valid MySQL-over-TLS server event was rejected")
if namespace["target_event"](dict(event, direction=1)):
    raise SystemExit("same-direction MySQL-over-TLS response evidence was accepted")
if namespace["target_event"](dict(event, semantic_result=0)):
    raise SystemExit("incomplete MySQL-over-TLS request evidence was accepted")
if namespace["target_event"](dict(event, semantic_status_code=1)):
    raise SystemExit("error MySQL-over-TLS response evidence was accepted as success")
if not namespace["control_event"](dict(event, pod_name="openssl-mysql-control-abc")):
    raise SystemExit("control MySQL-over-TLS event was not detected")
if not namespace["metadata_clean"]({"events": [event]}):
    raise SystemExit("valid MySQL metadata-only event was rejected")
leaky = dict(event, semantic_resource="SELECT id FROM tls_demo_items WHERE id = 1")
if namespace["metadata_clean"]({"events": [leaky]}):
    raise SystemExit("raw MySQL query evidence was accepted")
PY

python3 - <<'PY'
from pathlib import Path

compile(
    Path("support/scripts/protocol-overhead-compare.py").read_text(encoding="utf-8"),
    "support/scripts/protocol-overhead-compare.py",
    "exec",
)
PY

echo "[ci] k8s smoke status-code helpers reject malformed evidence"
python3 - <<'PY'
import ast
from pathlib import Path

text = Path("support/scripts/k8s-smoke-test.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-smoke-test.sh:embedded-python")
wanted = {
    "semantic_status_code_violations",
    "kafka_status_code_violations",
    "is_kafka_event",
    "method_has_status_count",
}
nodes = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in wanted]
found = {node.name for node in nodes if isinstance(node, ast.FunctionDef)}
missing = wanted - found
if missing:
    raise SystemExit(f"missing helper function(s): {sorted(missing)}")

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {
    "MAX_KAFKA_STATUS_CODE": 200,
    "summarize_event": lambda event: event,
}
exec(compile(module, "support/scripts/k8s-smoke-test.sh:status-helper-test", "exec"), namespace)

semantic_violations = namespace["semantic_status_code_violations"]
kafka_violations = namespace["kafka_status_code_violations"]
method_has_status_count = namespace["method_has_status_count"]

def reasons(violations):
    return {item.get("reason") for item in violations}

generic_missing = semantic_violations({"events": [
    {"semantic_protocol": "amqp", "semantic_status": "ERROR_404"},
]})
if "missing ERROR semantic_status_code" not in reasons(generic_missing):
    raise SystemExit(f"generic missing code was not rejected: {generic_missing}")

generic_mismatch = semantic_violations({"events": [
    {"semantic_protocol": "amqp", "semantic_status": "ERROR_404", "semantic_status_code": 200},
]})
if "semantic status/code mismatch" not in reasons(generic_mismatch):
    raise SystemExit(f"generic mismatch was not rejected: {generic_mismatch}")

generic_ok = semantic_violations({"events": [
    {"semantic_protocol": "amqp", "semantic_status": "ERROR_404", "semantic_status_code": 404},
]})
if generic_ok:
    raise SystemExit(f"generic matching ERROR status/code should pass: {generic_ok}")

kafka_missing = kafka_violations({"events": [
    {"semantic_protocol": "kafka", "semantic_status": "ERROR_3"},
]})
if "missing ERROR semantic_status_code" not in reasons(kafka_missing):
    raise SystemExit(f"Kafka missing code was not rejected: {kafka_missing}")

kafka_range = kafka_violations({"events": [
    {"semantic_protocol": "kafka", "semantic_status": "ERROR_26925", "semantic_status_code": 26925},
]})
if "semantic_status_code out of range" not in reasons(kafka_range):
    raise SystemExit(f"Kafka out-of-range code was not rejected: {kafka_range}")

kafka_ok = kafka_violations({"events": [
    {"semantic_protocol": "kafka", "semantic_status": "ERROR_3", "semantic_status_code": 3},
]})
if kafka_ok:
    raise SystemExit(f"Kafka matching ERROR status/code should pass: {kafka_ok}")

if not method_has_status_count({"status_counts": [{"status": 0, "count": 2}]}, 0):
    raise SystemExit("method status count helper did not accept positive status count")

if method_has_status_count({"status_counts": [{"status": 0, "count": 0}]}, 0):
    raise SystemExit("method status count helper accepted zero count")

if method_has_status_count({"status_counts": [{"status": "bad", "count": 2}]}, 0):
    raise SystemExit("method status count helper accepted malformed status")
PY

echo "[ci] k8s smoke semantic attribute helper rejects raw key evidence"
python3 - <<'PY'
import ast
from pathlib import Path

text = Path("support/scripts/k8s-smoke-test.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-smoke-test.sh:embedded-python")
wanted_constants = {
    "FORBIDDEN_PAYLOAD_FRAGMENTS",
    "FORBIDDEN_SEMANTIC_FIELD_FRAGMENTS",
    "FORBIDDEN_SEMANTIC_ATTRIBUTE_KEYS",
    "SEMANTIC_ATTRIBUTE_ALLOWLIST",
    "MAX_SEMANTIC_FIELD_VALUE_LEN",
}
wanted_functions = {
    "contains_forbidden_fragment",
    "semantic_attributes_clean",
}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id in wanted_constants for target in node.targets):
        nodes.append(node)
    if isinstance(node, ast.FunctionDef) and node.name in wanted_functions:
        nodes.append(node)

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {}
exec(compile(module, "support/scripts/k8s-smoke-test.sh:semantic-attribute-clean-test", "exec"), namespace)

semantic_attributes_clean = namespace["semantic_attributes_clean"]
if semantic_attributes_clean({"semantic_protocol": "redis", "semantic_attributes": {"key": "raw-key"}}):
    raise SystemExit("semantic attribute helper accepted raw key attribute")
if semantic_attributes_clean({"semantic_protocol": "redis", "semantic_attributes": {"KEY": "raw-key"}}):
    raise SystemExit("semantic attribute helper accepted uppercase raw key attribute")
if semantic_attributes_clean({"semantic_protocol": "amqp", "semantic_attributes": {"channel": "1"}}):
    raise SystemExit("semantic attribute helper accepted non-allowlisted channel attribute")
if semantic_attributes_clean({"semantic_attributes": {"key_shape": "key:len<=16"}}):
    raise SystemExit("semantic attribute helper accepted attributes without semantic protocol")
if not semantic_attributes_clean({"semantic_protocol": "redis", "semantic_attributes": {"key_shape": "key:len<=16"}}):
    raise SystemExit("semantic attribute helper rejected redacted Redis key_shape")
if not semantic_attributes_clean({"semantic_protocol": "cassandra", "semantic_attributes": {"keyspace": "nefi_demo"}}):
    raise SystemExit("semantic attribute helper rejected Cassandra keyspace")
PY

echo "[ci] k8s smoke Cassandra detail requires keyspace evidence"
python3 - <<'PY'
import ast
import copy
from pathlib import Path

text = Path("support/scripts/k8s-smoke-test.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-smoke-test.sh:embedded-python")
wanted = {
    "contains_forbidden_fragment",
    "semantic_attributes_clean",
    "latency_detail_attributes_clean",
    "method_has_status_count",
    "has_latency_summary",
    "is_cassandra_latency_detail",
}
wanted_constants = {
    "FORBIDDEN_PAYLOAD_FRAGMENTS",
    "FORBIDDEN_SEMANTIC_FIELD_FRAGMENTS",
    "FORBIDDEN_SEMANTIC_ATTRIBUTE_KEYS",
    "SEMANTIC_ATTRIBUTE_ALLOWLIST",
    "MAX_SEMANTIC_FIELD_VALUE_LEN",
}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id in wanted_constants for target in node.targets):
        nodes.append(node)
    if isinstance(node, ast.FunctionDef) and node.name in wanted:
        nodes.append(node)
found = {node.name for node in nodes if isinstance(node, ast.FunctionDef)}
missing = wanted - found
if missing:
    raise SystemExit(f"missing helper function(s): {sorted(missing)}")

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {}
exec(compile(module, "support/scripts/k8s-smoke-test.sh:cassandra-detail-test", "exec"), namespace)

valid_detail = {
    "sample_count": 1,
    "avg_latency_ms": 1.0,
    "p50_ms": 1.0,
    "p95_ms": 1.0,
    "p99_ms": 1.0,
    "methods": [
        {
            "protocol": "cassandra",
            "method": "SELECT",
            "path": "query:select-fingerprint",
            "total": 1,
            "attributes": {
                "operation": "SELECT",
                "keyspace": "nefi_demo",
                "table": "demo_items",
                "status": "OK",
            },
            "status_counts": [{"status": 0, "count": 1}],
        },
        {
            "protocol": "cassandra",
            "method": "INSERT",
            "path": "query:insert-fingerprint",
            "total": 1,
            "attributes": {
                "operation": "INSERT",
                "keyspace": "nefi_demo",
                "table": "demo_items",
                "status": "OK",
            },
            "status_counts": [{"status": 0, "count": 1}],
        },
    ],
}

is_cassandra_latency_detail = namespace["is_cassandra_latency_detail"]
if not is_cassandra_latency_detail(valid_detail):
    raise SystemExit("valid Cassandra detail with keyspace should pass")

missing_keyspace = copy.deepcopy(valid_detail)
for method in missing_keyspace["methods"]:
    method["attributes"].pop("keyspace")
if is_cassandra_latency_detail(missing_keyspace):
    raise SystemExit("Cassandra detail without keyspace should fail")

wrong_keyspace = copy.deepcopy(valid_detail)
wrong_keyspace["methods"][0]["attributes"]["keyspace"] = "other"
if is_cassandra_latency_detail(wrong_keyspace):
    raise SystemExit("Cassandra detail with wrong keyspace should fail")

missing_operation = copy.deepcopy(valid_detail)
missing_operation["methods"][0]["attributes"].pop("operation")
if is_cassandra_latency_detail(missing_operation):
    raise SystemExit("Cassandra detail without operation attribute should fail")
PY

echo "[ci] k8s smoke optional detail helpers require semantic operation attributes"
python3 - <<'PY'
import ast
import copy
from pathlib import Path

text = Path("support/scripts/k8s-smoke-test.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-smoke-test.sh:embedded-python")
wanted = {
    "contains_forbidden_fragment",
    "semantic_attributes_clean",
    "latency_detail_attributes_clean",
    "method_has_status_count",
    "has_latency_summary",
    "is_sql_latency_detail",
    "kafka_topic_matches",
    "is_kafka_latency_detail",
    "is_amqp_detail",
    "is_nats_detail",
    "is_mongo_detail",
    "is_cassandra_latency_detail",
    "summarize_latency_detail",
}
wanted_constants = {
    "FORBIDDEN_PAYLOAD_FRAGMENTS",
    "FORBIDDEN_SEMANTIC_FIELD_FRAGMENTS",
    "FORBIDDEN_SEMANTIC_ATTRIBUTE_KEYS",
    "SEMANTIC_ATTRIBUTE_ALLOWLIST",
    "MAX_SEMANTIC_FIELD_VALUE_LEN",
}
nodes = []
for node in tree.body:
    if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id in wanted_constants for target in node.targets):
        nodes.append(node)
    if isinstance(node, ast.FunctionDef) and node.name in wanted:
        nodes.append(node)
found = {node.name for node in nodes if isinstance(node, ast.FunctionDef)}
missing = wanted - found
if missing:
    raise SystemExit(f"missing helper function(s): {sorted(missing)}")

module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {"kafka_topic": "orders"}
exec(compile(module, "support/scripts/k8s-smoke-test.sh:optional-detail-operation-test", "exec"), namespace)


def detail(methods):
    return {
        "sample_count": 2,
        "matched_events": 2,
        "total_latency_samples": 2,
        "avg_latency_ms": 1.0,
        "p50_ms": 1.0,
        "p95_ms": 1.0,
        "p99_ms": 1.0,
        "methods": methods,
    }


status_counts = [{"status": 0, "count": 1}]
postgres_valid = detail([
    {
        "protocol": "postgresql",
        "method": "SELECT",
        "path": "query:fingerprint",
        "total": 1,
        "avg_latency_ms": 1.0,
        "attributes": {
            "operation": "SELECT",
            "command": "QUERY",
            "table": "demo_items",
            "status": "OK",
        },
        "status_counts": status_counts,
    },
])
if not namespace["is_sql_latency_detail"](postgres_valid, "postgresql"):
    raise SystemExit("valid PostgreSQL detail with operation/command attributes should pass")
postgres_missing_operation = copy.deepcopy(postgres_valid)
postgres_missing_operation["methods"][0]["attributes"].pop("operation")
if namespace["is_sql_latency_detail"](postgres_missing_operation, "postgresql"):
    raise SystemExit("PostgreSQL detail without operation attribute should fail")

mysql_valid = detail([
    {
        "protocol": "mysql",
        "method": "SELECT",
        "path": "query:fingerprint",
        "total": 1,
        "avg_latency_ms": 1.0,
        "attributes": {
            "operation": "SELECT",
            "command": "COM_QUERY",
            "table": "demo_items",
            "status": "OK",
        },
        "status_counts": status_counts,
    },
])
if not namespace["is_sql_latency_detail"](mysql_valid, "mysql"):
    raise SystemExit("valid MySQL detail with operation/command attributes should pass")
mysql_missing_command = copy.deepcopy(mysql_valid)
mysql_missing_command["methods"][0]["attributes"].pop("command")
if namespace["is_sql_latency_detail"](mysql_missing_command, "mysql"):
    raise SystemExit("MySQL detail without command attribute should fail")

kafka_valid = detail([
    {
        "protocol": "kafka",
        "method": "PRODUCE",
        "path": "topic:orders",
        "total": 1,
        "attributes": {"api": "PRODUCE", "direction": "producer", "topic": "orders", "status": "OK"},
        "status_counts": status_counts,
    },
    {
        "protocol": "kafka",
        "method": "FETCH",
        "path": "topic:orders",
        "total": 1,
        "attributes": {"api": "FETCH", "direction": "consumer", "topic": "orders", "status": "OK"},
        "status_counts": status_counts,
    },
])
if not namespace["is_kafka_latency_detail"](kafka_valid):
    raise SystemExit("valid Kafka detail with api attributes should pass")
kafka_missing_api = copy.deepcopy(kafka_valid)
kafka_missing_api["methods"][0]["attributes"].pop("api")
if namespace["is_kafka_latency_detail"](kafka_missing_api):
    raise SystemExit("Kafka detail without api attribute should fail")

amqp_valid = detail([
    {
        "protocol": "amqp",
        "method": "PUBLISH",
        "path": "routing:nefi.demo",
        "total": 1,
        "avg_latency_ms": 1.0,
        "attributes": {
            "method": "PUBLISH",
            "direction": "producer",
            "exchange": "amq.topic",
            "routing_key": "nefi.demo",
            "status": "ACK",
        },
        "status_counts": status_counts,
    },
])
if not namespace["is_amqp_detail"](amqp_valid):
    raise SystemExit("valid AMQP detail with method attribute should pass")
amqp_missing_method = copy.deepcopy(amqp_valid)
amqp_missing_method["methods"][0]["attributes"].pop("method")
if namespace["is_amqp_detail"](amqp_missing_method):
    raise SystemExit("AMQP detail without method attribute should fail")
amqp_extra_channel = copy.deepcopy(amqp_valid)
amqp_extra_channel["methods"][0]["attributes"]["channel"] = "1"
if namespace["is_amqp_detail"](amqp_extra_channel):
    raise SystemExit("AMQP detail with non-allowlisted channel attribute should fail")

nats_valid = detail([
    {
        "protocol": "nats",
        "method": "REQUEST",
        "path": "subject:svc.lookup",
        "total": 1,
        "avg_latency_ms": 1.0,
        "attributes": {
            "command": "REQUEST",
            "direction": "producer",
            "subject": "svc.lookup",
            "reply_to": "_INBOX.nefi",
            "status": "OK",
        },
        "status_counts": status_counts,
    },
])
if not namespace["is_nats_detail"](nats_valid):
    raise SystemExit("valid NATS detail with command attribute should pass")
nats_missing_command = copy.deepcopy(nats_valid)
nats_missing_command["methods"][0]["attributes"].pop("command")
if namespace["is_nats_detail"](nats_missing_command):
    raise SystemExit("NATS detail without command attribute should fail")

mongo_valid = detail([
    {
        "protocol": "mongodb",
        "method": "FIND",
        "path": "collection:demo_items",
        "total": 1,
        "avg_latency_ms": 1.0,
        "attributes": {
            "command": "FIND",
            "database": "nefi",
            "collection": "demo_items",
            "status": "OK",
        },
        "status_counts": status_counts,
    },
])
if not namespace["is_mongo_detail"](mongo_valid):
    raise SystemExit("valid MongoDB detail with command attribute should pass")
mongo_missing_command = copy.deepcopy(mongo_valid)
mongo_missing_command["methods"][0]["attributes"].pop("command")
if namespace["is_mongo_detail"](mongo_missing_command):
    raise SystemExit("MongoDB detail without command attribute should fail")

cassandra_valid = detail([
    {
        "protocol": "cassandra",
        "method": "SELECT",
        "path": "query:select-fingerprint",
        "total": 1,
        "attributes": {"operation": "SELECT", "keyspace": "nefi_demo", "table": "demo_items", "status": "OK"},
        "status_counts": status_counts,
    },
    {
        "protocol": "cassandra",
        "method": "INSERT",
        "path": "query:insert-fingerprint",
        "total": 1,
        "attributes": {"operation": "INSERT", "keyspace": "nefi_demo", "table": "demo_items", "status": "OK"},
        "status_counts": status_counts,
    },
])
if not namespace["is_cassandra_latency_detail"](cassandra_valid):
    raise SystemExit("valid Cassandra detail with operation attributes should pass")
cassandra_missing_operation = copy.deepcopy(cassandra_valid)
cassandra_missing_operation["methods"][0]["attributes"].pop("operation")
if namespace["is_cassandra_latency_detail"](cassandra_missing_operation):
    raise SystemExit("Cassandra detail without operation attribute should fail")

summary_input = detail([
    {
        "protocol": "nats",
        "method": "REQUEST",
        "path": "subject:svc.lookup",
        "total": 1,
        "avg_latency_ms": 1.0,
        "attributes": {
            "command": "REQUEST",
            "direction": "producer",
            "subject": "svc.lookup",
            "status": "OK",
        },
        "status_counts": status_counts,
    },
])
summary_input.update({
    "sample_limit": 1000,
    "total_latency_samples": 2,
    "samples_truncated": False,
    "scanned_events": 42,
    "scan_limit": 10000,
    "scan_limited": False,
    "method_summary_count": 1,
    "method_summary_limit": 8,
    "method_summaries_truncated": False,
})
summary = namespace["summarize_latency_detail"](summary_input)
for key in (
    "sample_limit",
    "total_latency_samples",
    "samples_truncated",
    "scanned_events",
    "scan_limit",
    "scan_limited",
    "method_summary_count",
    "method_summary_limit",
    "method_summaries_truncated",
):
    if key not in summary:
        raise SystemExit(f"summarize_latency_detail dropped {key}")
PY

require_text() {
  local file="$1"
  local expected="$2"

  if ! grep -Fq -- "$expected" "$file"; then
    echo "[ci] expected ${file} to contain: ${expected}" >&2
    exit 1
  fi
}

require_text_count_at_least() {
  local file="$1"
  local expected="$2"
  local min_count="$3"
  local count

  count="$(grep -F -- "$expected" "$file" | wc -l | tr -d '[:space:]')"
  if (( count < min_count )); then
    echo "[ci] expected ${file} to contain at least ${min_count} copies of: ${expected}; got ${count}" >&2
    exit 1
  fi
}

reject_text() {
  local file="$1"
  local unexpected="$2"

  if grep -Fq -- "$unexpected" "$file"; then
    echo "[ci] expected ${file} not to contain: ${unexpected}" >&2
    exit 1
  fi
}

echo "[ci] k8s smoke script includes payload exposure checks"
require_text support/scripts/k8s-ipv6-loopback-smoke.sh 'event.get("remote_addr") == "::1"'
require_text support/scripts/k8s-ipv6-loopback-smoke.sh 'int(event.get("remote_ip") or 0) == 0'
require_text support/scripts/k8s-ipv6-loopback-smoke.sh 'edge.get("target_type") == "loopback"'
require_text support/scripts/k8s-ipv6-loopback-smoke.sh 'event.get("pod_name") == workload_pod'
require_text support/scripts/k8s-ipv6-loopback-smoke.sh '"payload" not in event'
require_text support/deploy/demo-ipv6-loopback-workload.yaml "http://[::1]:18090/echo?msg=nefi-ipv6"
require_text support/scripts/k8s-smoke-test.sh "events_payload_clean"
require_text support/scripts/k8s-smoke-test.sh "events_semantic_attributes_clean"
require_text support/scripts/k8s-smoke-test.sh "events_semantic_fields_clean"
require_text support/scripts/k8s-smoke-test.sh "events_path_fields_clean"
require_text support/scripts/k8s-smoke-test.sh "contains_forbidden_fragment"
require_text support/scripts/k8s-smoke-test.sh "latency_detail_attributes_clean"
require_text support/scripts/k8s-smoke-test.sh "SEMANTIC_ATTRIBUTE_ALLOWLIST"
require_text support/scripts/k8s-smoke-test.sh "MAX_SEMANTIC_FIELD_VALUE_LEN"
require_text support/scripts/k8s-smoke-test.sh "websocket_payload_clean"
require_text support/scripts/k8s-smoke-test.sh "path-only"
require_text support/scripts/k8s-smoke-test.sh "payload-free, path-only, semantic status-code consistent, Kafka status-code sane, and allowlisted events/websocket messages"
require_text support/scripts/k8s-smoke-test.sh "observation/result separation with AMQP/NATS observation coverage"
require_text support/scripts/k8s-smoke-test.sh "observation_contract_version"
require_text support/scripts/k8s-smoke-test.sh "observation_contract_violations"
require_text support/scripts/k8s-smoke-test.sh "websocket event violated observation/result separation"
require_text support/scripts/k8s-smoke-test.sh "websocket event exposed unsafe semantic fields"
require_text support/scripts/k8s-smoke-test.sh "websocket event exposed unfiltered HTTP/gRPC path"
require_text support/scripts/k8s-smoke-test.sh "websocket event exposed inconsistent semantic status/code"
require_text support/scripts/k8s-smoke-test.sh "websocket semantic event message not observed"
require_text support/scripts/k8s-smoke-test.sh "semantic_status_codes_consistent"
require_text support/scripts/k8s-smoke-test.sh "semantic_status_code_violations"
require_text support/scripts/k8s-smoke-test.sh "negative semantic_status_code"
require_text support/scripts/k8s-smoke-test.sh "missing ERROR semantic_status_code"
require_text support/scripts/k8s-smoke-test.sh "method_has_status_count"
require_text_count_at_least support/scripts/k8s-smoke-test.sh "and method_has_status_count(method, 0)" 8
require_text support/scripts/k8s-smoke-test.sh "event_protocol_counts"
require_text support/scripts/k8s-smoke-test.sh "event_semantic_protocol_counts"
require_text support/scripts/k8s-smoke-test.sh "event_semantic_operation_counts"
require_text support/scripts/k8s-smoke-test.sh "topology_protocol_counts"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_TOPOLOGY_WINDOW_SECONDS"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EDGE_LATENCY_WINDOW_SECONDS"
require_text support/scripts/k8s-smoke-test.sh "topology_window_sec"
require_text support/scripts/k8s-smoke-test.sh "edge_latency_window_sec"
require_text support/scripts/k8s-smoke-test.sh "OPTIONAL_PROTOCOL_SAMPLES"
require_text support/scripts/k8s-smoke-test.sh "optional_protocol_window"
require_text support/scripts/k8s-smoke-test.sh "stale_optional_topology_edges"
require_text support/scripts/k8s-smoke-test.sh "unexpected_optional_api_events"
require_text support/scripts/k8s-smoke-test.sh "missing_expected_optional_protocols"
require_text support/scripts/k8s-smoke-test.sh "stale_topology_window"
require_text support/scripts/k8s-smoke-test.sh "unexpected_semantic_events_in_api_window"
require_text support/docs/user-guide.ko.md "optional_protocol_window"
require_text support/docs/user-guide.ko.md "stale_optional_topology_edges"
require_text support/docs/user-guide.ko.md "NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS"
require_text support/docs/troubleshooting.ko.md "optional_protocol_window"
require_text support/docs/troubleshooting.ko.md "unexpected_optional_api_events"
require_text support/docs/troubleshooting.ko.md "NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS"
require_text support/scripts/k8s-smoke-test.sh "sample_protocol_events"
require_text support/scripts/k8s-smoke-test.sh "sample_amqp_events"
require_text support/scripts/k8s-smoke-test.sh "bpf_main_events_submitted"

echo "[ci] k8s smoke script covers DNS and Redis semantic edges"
require_text support/scripts/k8s-smoke-test.sh "DNS semantic edge"
require_text support/scripts/k8s-smoke-test.sh "Redis semantic edge"
require_text support/scripts/k8s-smoke-test.sh "dns_remote_endpoint_allowed"
require_text support/scripts/k8s-smoke-test.sh "dns-trafficgen"
require_text support/scripts/k8s-smoke-test.sh "redis-trafficgen"
require_text support/scripts/k8s-smoke-test.sh "redis_detail_ok"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("key_shape")'
require_text support/docs/deployment.ko.md "HTTP, gRPC, DNS, Redis semantic edge"

echo "[ci] k8s smoke script supports optional SQL semantic checks"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_SQL"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_POSTGRES"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_MYSQL"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_MYSQL_SRC"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_MYSQL_DST_CONTAINS"
require_text support/scripts/k8s-smoke-test.sh "PostgreSQL semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "MySQL semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "postgres-trafficgen"
require_text support/scripts/k8s-smoke-test.sh "mysql-trafficgen"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("table") == "demo_items"'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("operation") == operation'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("command") in allowed_commands'
require_text support/scripts/k8s-smoke-test.sh '"COM_STMT_EXECUTE"'
require_text support/scripts/k8s-smoke-test.sh 'lambda detail: is_sql_latency_detail(detail, "postgresql")'
require_text support/scripts/k8s-smoke-test.sh 'lambda detail: is_sql_latency_detail(detail, "mysql")'

echo "[ci] k8s smoke script supports optional Kafka semantic checks"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_KAFKA"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_KAFKA_SRC"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_KAFKA_DST_CONTAINS"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_KAFKA_TOPIC"
require_text support/scripts/k8s-smoke-test.sh "Kafka Produce/FETCH semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "kafka-trafficgen"
require_text support/scripts/k8s-smoke-test.sh '"PRODUCE", "FETCH"'
require_text support/scripts/k8s-smoke-test.sh "MAX_KAFKA_STATUS_CODE"
require_text support/scripts/k8s-smoke-test.sh "kafka_status_codes_sane"
require_text support/scripts/k8s-smoke-test.sh "kafka_status_code_violations"
require_text support/scripts/k8s-smoke-test.sh "kafka_topic_matches"
require_text support/scripts/k8s-smoke-test.sh "topic.startswith(\"id:\")"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("api") == operation'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("direction") == want_direction'
require_text_count_at_least support/scripts/k8s-smoke-test.sh "fetch_matching_edge_latency(" 7

echo "[ci] k8s smoke script supports optional AMQP semantic checks"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_AMQP"
require_text support/scripts/k8s-smoke-test.sh "AMQP semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "amqp-trafficgen"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("method") == method.get("method")'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("exchange") == "amq.topic"'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("routing_key") == "nefi.demo"'
require_text support/scripts/k8s-smoke-test.sh "is_amqp_detail,"

echo "[ci] k8s smoke script supports optional NATS semantic checks"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_NATS"
require_text support/scripts/k8s-smoke-test.sh "NATS semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "nats-trafficgen"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("command") == method.get("method")'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("subject") == "svc.lookup"'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("reply_to")'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("status") == "OK"'
require_text support/scripts/k8s-smoke-test.sh "is_nats_detail,"

echo "[ci] k8s smoke script supports optional MongoDB semantic checks"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_MONGO"
require_text support/scripts/k8s-smoke-test.sh "MongoDB semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "mongodb-trafficgen"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("command") == method.get("method")'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("database") == "nefi"'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("collection") == "demo_items"'
require_text support/scripts/k8s-smoke-test.sh "is_mongo_detail,"

echo "[ci] k8s smoke script supports optional Cassandra semantic checks"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_EXPECT_CASSANDRA"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_CASSANDRA_SRC"
require_text support/scripts/k8s-smoke-test.sh "NEFI_SMOKE_CASSANDRA_DST_CONTAINS"
require_text support/scripts/k8s-smoke-test.sh "Cassandra semantic edge and latency detail"
require_text support/scripts/k8s-smoke-test.sh "cassandra-trafficgen"
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("operation") == method.get("method")'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("table") == "demo_items"'
require_text support/scripts/k8s-smoke-test.sh 'attrs.get("keyspace") == "nefi_demo"'
require_text support/scripts/k8s-smoke-test.sh "is_cassandra_latency_detail,"
require_text_count_at_least support/scripts/k8s-smoke-test.sh 'and attrs.get("status") == "OK"' 5

echo "[ci] optional protocol demo manifests are digest-pinned and wired to Makefile targets"
require_text support/deploy/demo-sql-workloads.yaml "docker.io/library/postgres@sha256:"
require_text support/deploy/demo-sql-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-sql-workloads.yaml "MYSQL_SERVICE_HOST"
require_text support/deploy/demo-sql-workloads.yaml "send_query"
require_text support/deploy/demo-sql-workloads.yaml "self.sock.recv(4096)"
require_text support/deploy/demo-sql-workloads.yaml "COM_QUERY"
require_text support/deploy/demo-mysql-live-workloads.yaml "docker.io/library/mysql@sha256:"
require_text support/deploy/demo-mysql-live-workloads.yaml "MYSQL_LIVE_SERVICE_HOST"
require_text support/deploy/demo-mysql-live-workloads.yaml "--mysql-native-password=ON"
require_text support/deploy/demo-mysql-live-workloads.yaml "mysql_native_password"
require_text support/deploy/demo-mysql-live-workloads.yaml "--ssl-mode=DISABLED"
require_text support/deploy/demo-mysql-live-workloads.yaml "--connect-timeout=3"
require_text support/deploy/demo-mysql-live-workloads.yaml "--connect-timeout=5"
require_text support/deploy/demo-mysql-live-workloads.yaml "--unbuffered"
require_text support/deploy/demo-mysql-live-workloads.yaml "| mysql --protocol=TCP"
require_text support/deploy/demo-mysql-live-workloads.yaml "mysql live trafficgen query count="
reject_text support/deploy/demo-mysql-live-workloads.yaml "--get-server-public-key"
reject_text support/deploy/demo-mysql-live-workloads.yaml "-e \"CREATE TABLE"
require_text support/docs/user-guide.ko.md "MySQL live server/client canary"
require_text support/docs/user-guide.ko.md "demo-protocol-validate-gated PROTOCOL=mysql-live"
require_text support/docs/user-guide.ko.md "Kafka live broker/client canary"
require_text support/docs/user-guide.ko.md "demo-protocol-validate-gated PROTOCOL=kafka-live"
require_text support/docs/user-guide.ko.md "60초 short soak와 gate checker를 통과"
reject_text support/docs/user-guide.ko.md "MySQL live server/client gap canary"
reject_text support/docs/user-guide.ko.md "known gap"
require_text support/docs/operational-safety.ko.md "demo-mysql-live-*"
require_text support/docs/operational-safety.ko.md "60초 short soak"
reject_text support/docs/operational-safety.ko.md "known gap"
require_text support/deploy/demo-kafka-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-kafka-workloads.yaml "KAFKA_SERVICE_HOST"
require_text support/deploy/demo-kafka-workloads.yaml "API_PRODUCE = 0"
require_text support/deploy/demo-kafka-workloads.yaml "API_FETCH = 1"
require_text support/deploy/demo-kafka-workloads.yaml "self.sock.recv(4096)"
reject_text support/deploy/demo-kafka-workloads.yaml "kafka-console-producer.sh"
reject_text support/deploy/demo-kafka-workloads.yaml "kafka-console-consumer.sh"
reject_text support/deploy/demo-kafka-workloads.yaml "kafka-topics.sh"
require_text support/deploy/demo-kafka-live-workloads.yaml "docker.io/redpandadata/redpanda@sha256:"
require_text support/deploy/demo-kafka-live-workloads.yaml "redpanda"
require_text support/deploy/demo-kafka-live-workloads.yaml "start"
require_text support/deploy/demo-kafka-live-workloads.yaml "--mode=dev-container"
require_text support/deploy/demo-kafka-live-workloads.yaml "KAFKA_LIVE_SERVICE_HOST"
require_text support/deploy/demo-kafka-live-workloads.yaml "--advertise-kafka-addr=PLAINTEXT://"
require_text support/deploy/demo-kafka-live-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-kafka-live-workloads.yaml "rpk cluster info"
require_text support/deploy/demo-kafka-live-workloads.yaml "rpk topic create"
require_text support/deploy/demo-kafka-live-workloads.yaml "API_PRODUCE = 0"
require_text support/deploy/demo-kafka-live-workloads.yaml "API_FETCH = 1"
require_text support/deploy/demo-kafka-live-workloads.yaml "produce_request"
require_text support/deploy/demo-kafka-live-workloads.yaml "fetch_request"
require_text support/deploy/demo-kafka-live-workloads.yaml "Redpanda-supported Fetch API version"
require_text support/deploy/demo-kafka-live-workloads.yaml "self.sock.recv(4096)"
require_text support/deploy/demo-kafka-live-workloads.yaml "kafka live trafficgen request count="
require_text support/deploy/demo-amqp-workloads.yaml "docker.io/library/rabbitmq@sha256:"
require_text support/deploy/demo-amqp-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-amqp-workloads.yaml "amqp trafficgen published count="
require_text support/deploy/demo-amqp-workloads.yaml "sock.recv(4096)"
reject_text support/deploy/demo-amqp-workloads.yaml "recv_exact(sock, 7)"
require_text support/deploy/demo-nats-workloads.yaml "docker.io/library/nats@sha256:"
require_text support/deploy/demo-nats-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-nats-workloads.yaml 'conn.send(f"PUB svc.lookup {reply} 4\r\nping\r\n".encode("ascii"))'
require_text support/deploy/demo-nats-workloads.yaml 'conn.send(f"SUB {reply} requester-sid\r\n".encode("ascii"))'
require_text support/deploy/demo-nats-workloads.yaml "nats trafficgen request count="
require_text support/deploy/demo-nats-workloads.yaml "self.sock.recv(4096)"
reject_text support/deploy/demo-nats-workloads.yaml "sock.recv(1)"
require_text support/deploy/demo-mongo-workloads.yaml "docker.io/library/mongo@sha256:"
require_text support/deploy/demo-mongo-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-mongo-workloads.yaml "OP_MSG = 2013"
require_text support/deploy/demo-mongo-workloads.yaml 'conn.call(command_doc("find", "demo_items", "nefi"))'
require_text support/deploy/demo-mongo-workloads.yaml "mongodb trafficgen command count="
require_text support/deploy/demo-mongo-workloads.yaml "self.sock.recv(4096)"
reject_text support/deploy/demo-mongo-workloads.yaml "mongosh"
require_text support/deploy/demo-cassandra-workloads.yaml "docker.io/library/alpine@sha256:"
require_text support/deploy/demo-cassandra-workloads.yaml "cassandra trafficgen frame count="
require_text support/deploy/demo-cassandra-live-workloads.yaml "docker.io/library/cassandra@sha256:"
require_text support/deploy/demo-cassandra-live-workloads.yaml "docker.io/library/python@sha256:"
require_text support/deploy/demo-cassandra-live-workloads.yaml '"CQL_VERSION": "3.0.0"'
require_text support/deploy/demo-cassandra-live-workloads.yaml "CASSANDRA_LIVE_SERVICE_HOST"
require_text support/deploy/demo-cassandra-live-workloads.yaml "cassandra live trafficgen query count="
require_text support/deploy/demo-cassandra-live-workloads.yaml "self.sock.recv(4096)"
reject_text support/deploy/demo-cassandra-live-workloads.yaml "cqlsh"
require_text support/deploy/demo-openssl-http-workloads.yaml "docker.io/library/nginx@sha256:"
require_text support/deploy/demo-openssl-http-workloads.yaml "docker.io/curlimages/curl@sha256:"
require_text support/deploy/demo-openssl-http-workloads.yaml "openssl-http-target"
require_text support/deploy/demo-openssl-http-workloads.yaml "openssl-http-control"
require_text support/deploy/demo-openssl-http-workloads.yaml "nefi-agent: enabled"
require_text support/deploy/demo-openssl-http-workloads.yaml "token=must-not-leak"
require_text support/deploy/demo-openssl-http-workloads.yaml "listen 8443 ssl http2;"
require_text support/deploy/demo-openssl-http-workloads.yaml "/grpcbin.GRPCBin/Empty"
require_text support/deploy/demo-openssl-http-workloads.yaml "/grpcbin.GRPCBin/Control"
require_text support/deploy/demo-openssl-http-workloads.yaml "openssl h2 target traffic count="
require_text support/deploy/demo-openssl-http-workloads.yaml "openssl h2 control traffic count="
require_text support/deploy/demo-openssl-redis-workloads.yaml "docker.io/library/redis@sha256:"
require_text support/deploy/demo-openssl-redis-workloads.yaml "--tls-port"
require_text support/deploy/demo-openssl-redis-workloads.yaml "openssl-redis-target"
require_text support/deploy/demo-openssl-redis-workloads.yaml "openssl-redis-control"
require_text support/deploy/demo-openssl-redis-workloads.yaml "openssl redis target traffic count="
require_text support/deploy/demo-openssl-redis-workloads.yaml "openssl redis control traffic count="
require_text support/deploy/demo-openssl-redis-workloads.yaml "secret-token-value"
require_text support/deploy/demo-openssl-postgres-workloads.yaml "docker.io/library/postgres@sha256:"
require_text support/deploy/demo-openssl-postgres-workloads.yaml "ssl=on"
require_text support/deploy/demo-openssl-postgres-workloads.yaml "sslmode=require"
require_text support/deploy/demo-openssl-postgres-workloads.yaml "openssl-postgres-target"
require_text support/deploy/demo-openssl-postgres-workloads.yaml "openssl-postgres-control"
require_text support/deploy/demo-openssl-postgres-workloads.yaml "openssl postgres target traffic count="
require_text support/deploy/demo-openssl-postgres-workloads.yaml "openssl postgres control traffic count="
require_text support/deploy/demo-openssl-postgres-workloads.yaml "secret-token-value"
require_text support/deploy/demo-openssl-mysql-workloads.yaml "docker.io/library/mysql@sha256:"
require_text support/deploy/demo-openssl-mysql-workloads.yaml "--require-secure-transport=ON"
require_text support/deploy/demo-openssl-mysql-workloads.yaml "--ssl-mode=REQUIRED"
require_text support/deploy/demo-openssl-mysql-workloads.yaml "openssl-mysql-target"
require_text support/deploy/demo-openssl-mysql-workloads.yaml "openssl-mysql-control"
require_text support/deploy/demo-openssl-mysql-workloads.yaml "openssl mysql target traffic count="
require_text support/deploy/demo-openssl-mysql-workloads.yaml "openssl mysql control traffic count="
require_text support/deploy/demo-openssl-mysql-workloads.yaml "secret-token-value"
require_text support/deploy/demo-sql-workloads.yaml "postgres trafficgen query count="
require_text support/deploy/demo-sql-workloads.yaml "mysql trafficgen query count="
require_text support/deploy/demo-mysql-live-workloads.yaml "mysql live trafficgen query count="
require_text support/deploy/demo-kafka-workloads.yaml "kafka trafficgen request count="
require_text support/deploy/demo-kafka-live-workloads.yaml "kafka live trafficgen request count="
require_text support/Makefile "demo-sql-up:"
require_text support/Makefile "demo-wait-log:"
require_text support/Makefile "postgres trafficgen query count="
require_text support/Makefile "demo-sql-overhead:"
require_text support/Makefile "demo-sql-soak:"
require_text support/Makefile "demo-mysql-live-up:"
require_text support/Makefile "mysql live trafficgen query count="
require_text support/Makefile "demo-mysql-live-overhead:"
require_text support/Makefile "demo-mysql-live-soak:"
require_text support/Makefile "NEFI_SMOKE_EXPECT_POSTGRES=0"
require_text support/Makefile "NEFI_SMOKE_EXPECT_MYSQL=1"
require_text support/Makefile "NEFI_SMOKE_MYSQL_SRC="
require_text support/Makefile "NEFI_SMOKE_MYSQL_DST_CONTAINS=mysql-live"
require_text support/Makefile "demo-kafka-up:"
require_text support/Makefile "kafka trafficgen request count="
require_text support/Makefile "demo-kafka-overhead:"
require_text support/Makefile "demo-kafka-soak:"
require_text support/Makefile "demo-kafka-live-up:"
require_text support/Makefile "kafka live trafficgen request count="
require_text support/Makefile "demo-kafka-live-overhead:"
require_text support/Makefile "demo-kafka-live-soak:"
require_text support/Makefile "NEFI_SMOKE_KAFKA_SRC="
require_text support/Makefile "NEFI_SMOKE_KAFKA_DST_CONTAINS=kafka-live"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=kafka-live"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=kafka-live"
require_text support/Makefile "demo-amqp-up:"
require_text support/Makefile "amqp trafficgen published count="
require_text support/Makefile "demo-amqp-overhead:"
require_text support/Makefile "demo-amqp-soak:"
require_text support/Makefile "demo-nats-up:"
require_text support/Makefile "nats trafficgen request count="
require_text support/Makefile "demo-nats-overhead:"
require_text support/Makefile "demo-nats-soak:"
require_text support/Makefile "demo-mongo-up:"
require_text support/Makefile "mongodb trafficgen command count="
require_text support/Makefile "demo-mongo-overhead:"
require_text support/Makefile "demo-mongo-soak:"
require_text support/Makefile "demo-cassandra-up:"
require_text support/Makefile "cassandra trafficgen frame count="
require_text support/Makefile "demo-cassandra-overhead:"
require_text support/Makefile "demo-cassandra-soak:"
require_text support/Makefile "demo-cassandra-live-up:"
require_text support/Makefile "cassandra live trafficgen query count="
require_text support/Makefile "demo-cassandra-live-overhead:"
require_text support/Makefile "demo-cassandra-live-soak:"
require_text support/Makefile "demo-openssl-http-validate:"
require_text support/Makefile "demo-openssl-http-overhead:"
require_text support/Makefile "demo-openssl-http-soak:"
require_text support/Makefile "demo-openssl-h2-grpc-test:"
require_text support/Makefile "demo-openssl-h2-grpc-validate:"
require_text support/Makefile "demo-openssl-h2-grpc-custom-bio-test:"
require_text support/Makefile "demo-openssl-h2-grpc-custom-bio-validate:"
require_text support/Makefile "NEFI_OPENSSL_HTTP_CAPTURE_SIDE=client NEFI_OPENSSL_HTTP_EXPECT_GRPC=1"
require_text support/Makefile "NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-h2-grpc-custom-bio"
require_text support/Makefile "demo-openssl-custom-bio-test:"
require_text support/Makefile "demo-openssl-custom-bio-validate:"
require_text support/Makefile "demo-openssl-redis-up:"
require_text support/Makefile "demo-openssl-redis-test:"
require_text support/Makefile "demo-openssl-redis-overhead:"
require_text support/Makefile "demo-openssl-redis-soak:"
require_text support/Makefile "demo-openssl-redis-down:"
require_text support/Makefile "demo-openssl-redis-validate:"
require_text support/Makefile "NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-redis"
require_text support/Makefile "NEFI_OPENSSL_SMOKE_SCRIPT=support/scripts/k8s-openssl-redis-smoke.sh"
require_text support/Makefile "demo-openssl-postgres-up:"
require_text support/Makefile "demo-openssl-postgres-test:"
require_text support/Makefile "demo-openssl-postgres-overhead:"
require_text support/Makefile "demo-openssl-postgres-soak:"
require_text support/Makefile "demo-openssl-postgres-down:"
require_text support/Makefile "demo-openssl-postgres-validate:"
require_text support/Makefile "NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-postgres"
require_text support/Makefile "NEFI_OPENSSL_SMOKE_SCRIPT=support/scripts/k8s-openssl-postgres-smoke.sh"
require_text support/Makefile "demo-openssl-mysql-up:"
require_text support/Makefile "demo-openssl-mysql-test:"
require_text support/Makefile "demo-openssl-mysql-overhead:"
require_text support/Makefile "demo-openssl-mysql-soak:"
require_text support/Makefile "demo-openssl-mysql-down:"
require_text support/Makefile "demo-openssl-mysql-validate:"
require_text support/Makefile "demo-openssl-mysql-reconnect:"
require_text support/Makefile "NEFI_OPENSSL_RECONNECT_TARGET=demo-openssl-mysql-reconnect"
require_text support/Makefile "NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-mysql"
require_text support/Makefile "NEFI_OPENSSL_SMOKE_SCRIPT=support/scripts/k8s-openssl-mysql-smoke.sh"
reject_text support/Makefile "delete -f support/deploy/demo-openssl-http-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-openssl-redis-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-openssl-postgres-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-openssl-mysql-workloads.yaml"
require_text support/Makefile "demo-protocol-check:"
require_text support/Makefile "demo-protocol-require-enabled:"
require_text support/Makefile "demo-protocol-enable:"
require_text support/Makefile "demo-protocol-disable:"
require_text support/Makefile "demo-protocol-validate:"
reject_text support/Makefile "delete -f support/deploy/demo-sql-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-mysql-live-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-kafka-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-kafka-live-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-amqp-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-nats-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-mongo-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-cassandra-workloads.yaml"
reject_text support/Makefile "delete -f support/deploy/demo-cassandra-live-workloads.yaml"
require_text support/scripts/k8s-demo-protocol-toggle.sh "enable_kafka_semantic"
require_text support/scripts/k8s-demo-protocol-toggle.sh "manifest preflight failed"
require_text support/scripts/k8s-demo-protocol-toggle.sh "missing arg"
require_text support/scripts/k8s-demo-protocol-toggle.sh "missing env"
require_text support/scripts/k8s-demo-protocol-toggle.sh "make deploy-canary or make deploy-prod"
require_text support/scripts/k8s-demo-protocol-toggle.sh "protocol enable preflight failed"
require_text support/scripts/k8s-demo-protocol-toggle.sh "Run make demo-protocol-enable PROTOCOL="
require_text support/scripts/k8s-demo-protocol-toggle.sh "rollout restart"
require_text support/scripts/k8s-demo-protocol-toggle.sh "protocol cleanup summary"
require_text support/scripts/k8s-demo-protocol-toggle.sh "agent_bpf_protocol_filter_default"
require_text support/scripts/k8s-demo-protocol-toggle.sh "NEFI_PROTOCOL_CLEANUP_LOG_ATTEMPTS"
require_text support/scripts/k8s-demo-protocol-toggle.sh "NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS"
require_text support/scripts/k8s-demo-protocol-toggle.sh "--since-time="
require_text support/scripts/k8s-demo-protocol-toggle.sh "agent_bpf_protocol_filter_since_time"
require_text support/scripts/k8s-demo-protocol-validate.sh "demo-protocol-enable"
require_text support/scripts/k8s-demo-protocol-validate.sh "demo-protocol-disable"
require_text support/scripts/k8s-demo-protocol-validate.sh "MAKE_BIN"
require_text support/scripts/k8s-demo-protocol-validate.sh "cleanup"
require_text support/scripts/k8s-demo-protocol-validate.sh "cassandra-live"
require_text support/scripts/k8s-demo-protocol-validate.sh "mysql-live"
require_text support/scripts/k8s-demo-protocol-validate.sh "kafka-live"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "protocol-gate-check"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "tee"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "gated validation failed before gate check"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "RUN_SOAK must be enabled for gated validation"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "resource budget"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh 'NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU_MILLICORES"'
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_PROTOCOL_GATE_STALE_PREFLIGHT"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_PROTOCOL_GATE_STALE_ATTEMPTS"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_PROTOCOL_GATE_STALE_DELAY_SECONDS"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "NEFI_SMOKE_TOPOLOGY_WINDOW_SECONDS"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "optional protocol topology window clean"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "stale_optional_topology_edges"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "unexpected_optional_api_events"
require_text support/scripts/k8s-demo-protocol-gated-validate.sh "k8s-latency-schema-check.sh"
require_text support/scripts/k8s-demo-openssl-http-validate.sh "restoring original agent image, args, and node selector"
require_text support/scripts/k8s-demo-openssl-http-validate.sh "restoring original server image"
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'verify-build-source.sh "$SERVER_IMAGE"'
require_text support/scripts/k8s-demo-openssl-http-validate.sh "--enable-openssl-uprobe="
require_text support/scripts/k8s-demo-openssl-http-validate.sh "--tls-uprobe-targets="
require_text support/scripts/k8s-demo-openssl-http-validate.sh "expected exactly one Ready nefi-agent=enabled node"
require_text support/scripts/k8s-demo-openssl-http-validate.sh "protocol-overhead-compare.py"
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'NEFI_OPENSSL_HTTP_CAPTURE_SIDE="$CAPTURE_SIDE"'
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'NEFI_OPENSSL_HTTP_EXPECT_GRPC="$expect_grpc"'
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'NEFI_OVERHEAD_PROTOCOL="$OVERHEAD_PROTOCOL"'
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'NEFI_OPENSSL_DEMO_UP_TARGET'
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'NEFI_OPENSSL_DEMO_DOWN_TARGET'
require_text support/scripts/k8s-demo-openssl-http-validate.sh 'NEFI_OPENSSL_SMOKE_SCRIPT'
python3 - <<'PY'
from pathlib import Path

runner = Path("support/scripts/k8s-demo-openssl-http-validate.sh").read_text()
attached = runner.index("if (( attached == 0 )); then")
reconnect = runner.index('run_make "$RECONNECT_TARGET"')
smoke = runner.index("\nrun_smoke\n", reconnect)
if not attached < reconnect < smoke:
    raise SystemExit("controlled TLS reconnect must run after attach and before semantic smoke")
pod_baseline = runner.index('capture_pod_snapshot >"$pods_before"')
candidate = runner.index('echo "[openssl-http] capturing TLS-enabled candidate overhead"')
pod_result = runner.index('capture_pod_snapshot >"$pods_after"')
pod_check = runner.index('python3 support/scripts/soak-restart-check.py compare "$pods_before" "$pods_after"')
passed = runner.index('echo "[openssl-http] PASS agent_image=')
if not smoke < pod_baseline < candidate < pod_result < pod_check < passed:
    raise SystemExit("TLS candidate evidence must check Pod identities after reconnect and before PASS")
if 'snapshot --namespaces ""' not in runner:
    raise SystemExit("TLS candidate Pod stability must include all namespaces")
makefile = Path("support/Makefile").read_text()
target = makefile.split("demo-openssl-mysql-reconnect:\n", 1)[1].split("\n\n", 1)[0]
restart = next(line for line in target.splitlines() if "rollout restart" in line)
if restart.split("rollout restart", 1)[1].split() != [
    "deployment/openssl-mysql-client", "deployment/openssl-mysql-control-client"
]:
    raise SystemExit("MySQL TLS reconnect must restart only the two controlled demo clients")
PY
require_text support/scripts/k8s-openssl-http-smoke.sh "control_semantic_edge_count"
require_text support/scripts/k8s-openssl-http-smoke.sh "target_grpc_event_count"
require_text support/scripts/k8s-openssl-http-smoke.sh "grpc_latency_ok"
require_text support/scripts/k8s-openssl-http-smoke.sh "bpf_ssl_ringbuf_reserve_failed"
require_text support/scripts/k8s-openssl-http-smoke.sh "must-not-leak"
require_text support/scripts/k8s-openssl-http-smoke.sh 'expected_direction = 0 if capture_side == "server" else 1'
require_text support/scripts/k8s-openssl-http-smoke.sh 'expected_remote_kind = "workload" if capture_side == "server" else "service"'
require_text support/scripts/k8s-openssl-http-smoke.sh 'expected_remote_port = None if capture_side == "server" else 8443'
require_text support/scripts/k8s-openssl-http-smoke.sh '(event.get("remote_port") or 0) > 0'
require_text support/scripts/k8s-openssl-http-smoke.sh 'event.get("remote_port") == expected_remote_port'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'event.get("semantic_protocol") == "redis"'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'event.get("semantic_result") == 1'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'event.get("direction") == 0'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'event.get("remote_kind") == "workload"'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'control_semantic_edge_count'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'bpf_ssl_ringbuf_reserve_failed'
require_text support/scripts/k8s-openssl-redis-smoke.sh 'secret-token-value'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'event.get("semantic_protocol") == "postgresql"'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'event.get("semantic_result") == 1'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'event.get("direction") == 0'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'event.get("remote_kind") == "workload"'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'control_semantic_edge_count'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'bpf_ssl_ringbuf_reserve_failed'
require_text support/scripts/k8s-openssl-postgres-smoke.sh 'secret-token-value'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'event.get("semantic_protocol") == "mysql"'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'event.get("semantic_result") == 1'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'event.get("direction") == 0'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'event.get("remote_kind") == "workload"'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'control_semantic_edge_count'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'bpf_ssl_ringbuf_reserve_failed'
require_text support/scripts/k8s-openssl-mysql-smoke.sh 'secret-token-value'
require_text support/scripts/k8s-latency-schema-check.sh "p50_ms"
require_text support/scripts/k8s-latency-schema-check.sh "latency_schema_check"
require_text support/scripts/k8s-latency-schema-check.sh "/api/v1/topology/edge/latency"
require_text support/Makefile "demo-latency-schema-check:"
require_text support/Makefile "NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT"
require_text support/Makefile "NEFI_PROTOCOL_GATE_STALE_PREFLIGHT"
require_text support/Makefile "NEFI_PROTOCOL_GATE_STALE_ATTEMPTS"
require_text support/Makefile "NEFI_PROTOCOL_GATE_STALE_DELAY_SECONDS"
require_text support/Makefile "NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS"
require_text support/Makefile 'NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$(NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES)"'
require_text_count_at_least support/Makefile "demo-protocol-require-enabled PROTOCOL=sql" 6
require_text_count_at_least support/Makefile "demo-protocol-require-enabled PROTOCOL=kafka" 6
require_text_count_at_least support/Makefile "demo-protocol-require-enabled PROTOCOL=amqp" 3
require_text_count_at_least support/Makefile "demo-protocol-require-enabled PROTOCOL=nats" 3
require_text_count_at_least support/Makefile "demo-protocol-require-enabled PROTOCOL=mongo" 3
require_text_count_at_least support/Makefile "demo-protocol-require-enabled PROTOCOL=cassandra" 6
require_text support/Makefile "NEFI_SMOKE_EXPECT_SQL=1"
require_text support/Makefile "NEFI_SMOKE_EXPECT_KAFKA=1"
require_text support/Makefile "NEFI_SMOKE_EXPECT_AMQP=1"
require_text support/Makefile "NEFI_SMOKE_EXPECT_NATS=1"
require_text support/Makefile "NEFI_SMOKE_EXPECT_MONGO=1"
require_text support/Makefile "NEFI_SMOKE_EXPECT_CASSANDRA=1"
require_text support/Makefile "NEFI_SMOKE_EXPECT_MYSQL=1"
require_text support/Makefile "NEFI_SMOKE_CASSANDRA_SRC="
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_SQL"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_POSTGRES"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_MYSQL"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_MYSQL_SRC"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_MYSQL_DST_CONTAINS"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_KAFKA"
require_text support/scripts/protocol-gate-check.py '"kafka-live"'
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_AMQP"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_NATS"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_MONGO"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_EXPECT_CASSANDRA"
require_text support/scripts/k8s-soak-test.sh "NEFI_SMOKE_CASSANDRA_SRC"

echo "[ci] optional protocol label sets stay aligned"
python3 - <<'PY'
import importlib.util
import sys
from pathlib import Path


sys.dont_write_bytecode = True


def load_module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    if spec.loader is None:
        raise SystemExit(f"missing loader for {path}")
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def shell_case_labels(path, marker):
    text = Path(path).read_text(encoding="utf-8")
    start = text.index(marker)
    case_lines = []
    for line in text[start:].splitlines():
        if line.strip() == "esac":
            break
        case_lines.append(line)
    else:
        raise SystemExit(f"{path}: missing esac for marker {marker!r}")

    labels = set()
    for line in case_lines:
        stripped = line.strip()
        if not stripped.endswith(")") or stripped.startswith("case "):
            continue
        pattern = stripped[:-1]
        if pattern in {'*', '""'}:
            continue
        for part in pattern.split("|"):
            label = part.strip().strip('"')
            if label and label != "*" and "$" not in label:
                labels.add(label)
    return labels


gate = load_module("support/scripts/protocol-gate-check.py", "protocol_gate_check_for_label_drift")
compare = load_module("support/scripts/protocol-overhead-compare.py", "protocol_overhead_compare_for_label_drift")

validate_labels = shell_case_labels("support/scripts/k8s-demo-protocol-validate.sh", 'case "$PROTOCOL" in')
gated_labels = shell_case_labels("support/scripts/k8s-demo-protocol-gated-validate.sh", 'case "$PROTOCOL" in')
toggle_labels = shell_case_labels("support/scripts/k8s-demo-protocol-toggle.sh", 'case "$protocol" in')
gate_labels = set(gate.PROTOCOLS)
canonical_gate_labels = {spec.name for spec in gate.PROTOCOLS.values()}
overhead_only_labels = set(compare.OVERHEAD_ONLY_PROTOCOLS)
overhead_labels = set(compare.SUPPORTED_PROTOCOLS) - {"base"} - overhead_only_labels
overhead_aliases = set(compare.PROTOCOL_ALIASES)

expected_validate_labels = {
    "sql",
    "postgresql",
    "mysql",
    "mysql-live",
    "kafka",
    "kafka-live",
    "amqp",
    "nats",
    "mongo",
    "mongodb",
    "cassandra",
    "cql",
    "cassandra-live",
    "cql-live",
}
expected_toggle_gap = {"mysql-live", "kafka-live", "cassandra-live", "cql-live"}

checks = [
    (validate_labels, expected_validate_labels, "protocol validate labels"),
    (gated_labels, expected_validate_labels, "gated protocol labels"),
    (validate_labels - toggle_labels, expected_toggle_gap, "live-only protocol labels"),
    (canonical_gate_labels, overhead_labels, "canonical gate/overhead labels"),
    (
        overhead_only_labels,
        {"openssl-http", "openssl-h2-grpc", "openssl-h2-grpc-custom-bio", "openssl-redis", "openssl-postgres", "openssl-mysql"},
        "overhead-only protocol labels",
    ),
]
for got, want, label in checks:
    if got != want:
        raise SystemExit(f"{label} drift: got {sorted(got)!r}, want {sorted(want)!r}")

if not validate_labels <= gate_labels:
    raise SystemExit(f"gate checker missing labels: {sorted(validate_labels - gate_labels)!r}")
if not toggle_labels <= validate_labels:
    raise SystemExit(f"validate runner missing toggle labels: {sorted(toggle_labels - validate_labels)!r}")
if not overhead_aliases <= gate_labels:
    raise SystemExit(f"gate checker missing overhead aliases: {sorted(overhead_aliases - gate_labels)!r}")
PY

echo "[ci] k8s check scripts reject invalid output modes"
require_invalid_output_mode \
  smoke-output \
  "NEFI_SMOKE_OUTPUT must be full or summary" \
  env NEFI_SMOKE_OUTPUT=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  ipv6-loopback-wait \
  "NEFI_IPV6_SMOKE_WAIT_SECONDS must be a positive integer" \
  env NEFI_IPV6_SMOKE_WAIT_SECONDS=bad support/scripts/k8s-ipv6-loopback-smoke.sh

require_invalid_output_mode \
  openssl-http-smoke-output \
  "NEFI_OPENSSL_HTTP_OUTPUT must be full or summary" \
  env NEFI_OPENSSL_HTTP_OUTPUT=bad support/scripts/k8s-openssl-http-smoke.sh

require_invalid_output_mode \
  openssl-redis-smoke-output \
  "NEFI_OPENSSL_REDIS_OUTPUT must be full or summary" \
  env NEFI_OPENSSL_REDIS_OUTPUT=bad support/scripts/k8s-openssl-redis-smoke.sh

require_invalid_output_mode \
  openssl-postgres-smoke-output \
  "NEFI_OPENSSL_POSTGRES_OUTPUT must be full or summary" \
  env NEFI_OPENSSL_POSTGRES_OUTPUT=bad support/scripts/k8s-openssl-postgres-smoke.sh

require_invalid_output_mode \
  openssl-mysql-smoke-output \
  "NEFI_OPENSSL_MYSQL_OUTPUT must be full or summary" \
  env NEFI_OPENSSL_MYSQL_OUTPUT=bad support/scripts/k8s-openssl-mysql-smoke.sh

require_invalid_output_mode \
  openssl-http-smoke-capture-side \
  "NEFI_OPENSSL_HTTP_CAPTURE_SIDE must be server or client" \
  env NEFI_OPENSSL_HTTP_CAPTURE_SIDE=bad support/scripts/k8s-openssl-http-smoke.sh

require_invalid_output_mode \
  openssl-http-smoke-expect-grpc \
  "NEFI_OPENSSL_HTTP_EXPECT_GRPC must be 0/1 or true/false" \
  env NEFI_OPENSSL_HTTP_EXPECT_GRPC=bad support/scripts/k8s-openssl-http-smoke.sh

require_invalid_output_mode \
  openssl-http-latest-image \
  "AGENT_IMAGE must use an immutable non-latest tag or digest" \
  env AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:latest support/scripts/k8s-demo-openssl-http-validate.sh

require_invalid_output_mode \
  openssl-http-run-soak \
  "RUN_SOAK must be 0/1 or true/false" \
  env AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:canary SERVER_IMAGE=ghcr.io/gihongjo/nefi-server:canary RUN_SOAK=bad support/scripts/k8s-demo-openssl-http-validate.sh

require_invalid_output_mode \
  openssl-http-validate-expect-grpc \
  "NEFI_OPENSSL_HTTP_EXPECT_GRPC must be 0/1 or true/false" \
  env AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:canary SERVER_IMAGE=ghcr.io/gihongjo/nefi-server:canary NEFI_OPENSSL_HTTP_EXPECT_GRPC=bad support/scripts/k8s-demo-openssl-http-validate.sh

require_invalid_output_mode \
  openssl-http-capture-side \
  "NEFI_OPENSSL_HTTP_CAPTURE_SIDE must be server or client" \
  env AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:canary NEFI_OPENSSL_HTTP_CAPTURE_SIDE=bad support/scripts/k8s-demo-openssl-http-validate.sh

require_invalid_output_mode \
  openssl-http-missing-server-image \
  "SERVER_IMAGE is required" \
  env AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:canary support/scripts/k8s-demo-openssl-http-validate.sh

require_invalid_output_mode \
  openssl-http-latest-server-image \
  "SERVER_IMAGE must use an immutable non-latest tag or digest" \
  env AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:canary SERVER_IMAGE=ghcr.io/gihongjo/nefi-server:latest support/scripts/k8s-demo-openssl-http-validate.sh

require_invalid_output_mode \
  demo-protocol-action \
  "usage: PROTOCOL=sql|kafka|amqp|nats|mongo|cassandra" \
  support/scripts/k8s-demo-protocol-toggle.sh invalid

require_invalid_output_mode \
  demo-protocol-name \
  "unsupported PROTOCOL=bad" \
  env PROTOCOL=bad support/scripts/k8s-demo-protocol-toggle.sh check

require_invalid_output_mode \
  demo-protocol-validate-run-soak \
  "RUN_SOAK must be 0/1 or true/false" \
  env PROTOCOL=kafka RUN_SOAK=bad support/scripts/k8s-demo-protocol-validate.sh

require_invalid_output_mode \
  demo-protocol-validate-name \
  "unsupported PROTOCOL=bad" \
  env PROTOCOL=bad support/scripts/k8s-demo-protocol-validate.sh

require_invalid_output_mode \
  demo-protocol-gated-validate-safe-name \
  "PROTOCOL must be a safe label" \
  env PROTOCOL='bad/name' support/scripts/k8s-demo-protocol-gated-validate.sh

require_invalid_output_mode \
  demo-protocol-gated-validate-name \
  "unsupported PROTOCOL=bad" \
  env PROTOCOL=bad support/scripts/k8s-demo-protocol-gated-validate.sh

echo "[ci] demo protocol toggle preflight catches manifest drift"
fake_kubectl="$tmp_dir/fake-kubectl"
cat >"$fake_kubectl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

mode="${FAKE_KUBECTL_MODE:-ok}"
protocol_key="${FAKE_PROTOCOL_KEY:-enable_kafka_semantic}"
protocol_env="${FAKE_PROTOCOL_ENV:-NEFI_ENABLE_KAFKA_SEMANTIC}"
protocol_arg="${FAKE_PROTOCOL_ARG:---enable-kafka-semantic=\$(NEFI_ENABLE_KAFKA_SEMANTIC)}"
if [[ "${1:-}" == "-n" ]]; then
  shift 2
fi

emit_configmap() {
  local value="false"
  if [[ "$mode" == "enabled" ]]; then
    value="true"
  fi
  python3 - "$protocol_key" "$value" <<'PY'
import json
import sys

key, value = sys.argv[1:]
print(json.dumps({"data": {key: value}}))
PY
}

emit_daemonset() {
  local arg="$protocol_arg"
  if [[ "$mode" == "missing_arg" ]]; then
    arg="--server-addr=nefi-collector.nefi.svc.cluster.local:9090"
  fi
  python3 - "$protocol_env" "$protocol_key" "$arg" <<'PY'
import json
import sys

env_name, config_key, arg = sys.argv[1:]
print(json.dumps({
    "spec": {
        "template": {
            "spec": {
                "containers": [{
                    "name": "nefi-agent",
                    "args": [arg],
                    "env": [{
                        "name": env_name,
                        "valueFrom": {
                            "configMapKeyRef": {
                                "name": "nefi-agent-config",
                                "key": config_key,
                            },
                        },
                    }],
                }],
            },
        },
    },
}))
PY
}

case "${1:-} ${2:-} ${3:-}" in
  "get configmap nefi-agent-config")
    emit_configmap
    ;;
  "get daemonset nefi-agent")
    if [[ "${4:-}" == "-o" && "${5:-}" == jsonpath* ]]; then
      echo "2026-07-03T01:50:31+09:00"
    else
      emit_daemonset
    fi
    ;;
  "get pods -l")
    cat <<'JSON'
{"items":[{"metadata":{"name":"nefi-agent-a"}}]}
JSON
    ;;
  "logs pod/nefi-agent-a -c")
    cat <<'LOG'
============================================================
  Nefi Agent - eBPF Socket Data Capture (libbpf/CO-RE)
============================================================
[+] BPF loaded and tracepoints attached!
[+] BPF protocol filter: HTTP,HTTP2,DNS,Redis
LOG
    ;;
  "patch configmap nefi-agent-config")
    echo "configmap/nefi-agent-config patched"
    ;;
  "rollout restart daemonset/nefi-agent")
    echo "daemonset.apps/nefi-agent restarted"
    ;;
  "rollout status daemonset/nefi-agent")
    echo "daemon set \"nefi-agent\" successfully rolled out"
    ;;
  *)
    echo "unexpected fake kubectl args: $*" >&2
    exit 99
    ;;
esac
SH
chmod +x "$fake_kubectl"

assert_protocol_toggle_preflight() {
  local protocol="$1"
  local canonical_protocol="$2"
  local config_key="$3"
  local env_name="$4"
  local arg_name="$5"
  local safe_protocol="${protocol//[^A-Za-z0-9_.-]/_}"

  FAKE_PROTOCOL_KEY="$config_key" FAKE_PROTOCOL_ENV="$env_name" FAKE_PROTOCOL_ARG="$arg_name" \
    KUBECTL="$fake_kubectl" PROTOCOL="$protocol" \
    support/scripts/k8s-demo-protocol-toggle.sh check >"$tmp_dir/protocol-check-${safe_protocol}.out"
  grep -Fq "preflight OK" "$tmp_dir/protocol-check-${safe_protocol}.out"
  grep -Fq "$config_key through $env_name" "$tmp_dir/protocol-check-${safe_protocol}.out"

  FAKE_PROTOCOL_KEY="$config_key" FAKE_PROTOCOL_ENV="$env_name" FAKE_PROTOCOL_ARG="$arg_name" \
    FAKE_KUBECTL_MODE=enabled KUBECTL="$fake_kubectl" PROTOCOL="$protocol" \
    support/scripts/k8s-demo-protocol-toggle.sh require-enabled >"$tmp_dir/protocol-required-${safe_protocol}.out"
  grep -Fq "preflight OK" "$tmp_dir/protocol-required-${safe_protocol}.out"

  if FAKE_PROTOCOL_KEY="$config_key" FAKE_PROTOCOL_ENV="$env_name" FAKE_PROTOCOL_ARG="$arg_name" \
    KUBECTL="$fake_kubectl" PROTOCOL="$protocol" \
    support/scripts/k8s-demo-protocol-toggle.sh require-enabled >"$tmp_dir/protocol-disabled-${safe_protocol}.out" 2>&1; then
    echo "[ci] expected protocol require-enabled to fail when ConfigMap flag is false for ${protocol}" >&2
    exit 1
  fi
  grep -Fq "protocol enable preflight failed" "$tmp_dir/protocol-disabled-${safe_protocol}.out"
  grep -Fq "Run make demo-protocol-enable PROTOCOL=${canonical_protocol}" "$tmp_dir/protocol-disabled-${safe_protocol}.out"

  FAKE_PROTOCOL_KEY="$config_key" FAKE_PROTOCOL_ENV="$env_name" FAKE_PROTOCOL_ARG="$arg_name" \
    KUBECTL="$fake_kubectl" PROTOCOL="$protocol" \
    support/scripts/k8s-demo-protocol-toggle.sh enable >"$tmp_dir/protocol-enable-${safe_protocol}.out"
  grep -Fq "enabling ${canonical_protocol} semantic via ${config_key}" "$tmp_dir/protocol-enable-${safe_protocol}.out"
  grep -Fq "configmap/nefi-agent-config patched" "$tmp_dir/protocol-enable-${safe_protocol}.out"

  FAKE_PROTOCOL_KEY="$config_key" FAKE_PROTOCOL_ENV="$env_name" FAKE_PROTOCOL_ARG="$arg_name" \
    KUBECTL="$fake_kubectl" PROTOCOL="$protocol" \
    support/scripts/k8s-demo-protocol-toggle.sh disable >"$tmp_dir/protocol-disable-${safe_protocol}.out"
  grep -Fq "disabling ${canonical_protocol} semantic via ${config_key}" "$tmp_dir/protocol-disable-${safe_protocol}.out"
  grep -Fq "protocol cleanup summary" "$tmp_dir/protocol-disable-${safe_protocol}.out"
  grep -Fq '"config_disabled": true' "$tmp_dir/protocol-disable-${safe_protocol}.out"
  grep -Fq '"agent_bpf_protocol_filter_default": true' "$tmp_dir/protocol-disable-${safe_protocol}.out"

  if FAKE_PROTOCOL_KEY="$config_key" FAKE_PROTOCOL_ENV="$env_name" FAKE_PROTOCOL_ARG="$arg_name" \
    FAKE_KUBECTL_MODE=missing_arg KUBECTL="$fake_kubectl" PROTOCOL="$protocol" \
    support/scripts/k8s-demo-protocol-toggle.sh check >"$tmp_dir/protocol-missing-${safe_protocol}.out" 2>&1; then
    echo "[ci] expected protocol preflight to fail when live DaemonSet is missing the protocol arg for ${protocol}" >&2
    exit 1
  fi
  grep -Fq "missing arg ${arg_name}" "$tmp_dir/protocol-missing-${safe_protocol}.out"
}

assert_protocol_toggle_preflight sql sql enable_sql_semantic NEFI_ENABLE_SQL_SEMANTIC '--enable-sql-semantic=$(NEFI_ENABLE_SQL_SEMANTIC)'
assert_protocol_toggle_preflight postgresql sql enable_sql_semantic NEFI_ENABLE_SQL_SEMANTIC '--enable-sql-semantic=$(NEFI_ENABLE_SQL_SEMANTIC)'
assert_protocol_toggle_preflight mysql sql enable_sql_semantic NEFI_ENABLE_SQL_SEMANTIC '--enable-sql-semantic=$(NEFI_ENABLE_SQL_SEMANTIC)'
assert_protocol_toggle_preflight kafka kafka enable_kafka_semantic NEFI_ENABLE_KAFKA_SEMANTIC '--enable-kafka-semantic=$(NEFI_ENABLE_KAFKA_SEMANTIC)'
assert_protocol_toggle_preflight amqp amqp enable_amqp_semantic NEFI_ENABLE_AMQP_SEMANTIC '--enable-amqp-semantic=$(NEFI_ENABLE_AMQP_SEMANTIC)'
assert_protocol_toggle_preflight nats nats enable_nats_semantic NEFI_ENABLE_NATS_SEMANTIC '--enable-nats-semantic=$(NEFI_ENABLE_NATS_SEMANTIC)'
assert_protocol_toggle_preflight mongo mongo enable_mongo_semantic NEFI_ENABLE_MONGO_SEMANTIC '--enable-mongo-semantic=$(NEFI_ENABLE_MONGO_SEMANTIC)'
assert_protocol_toggle_preflight mongodb mongo enable_mongo_semantic NEFI_ENABLE_MONGO_SEMANTIC '--enable-mongo-semantic=$(NEFI_ENABLE_MONGO_SEMANTIC)'
assert_protocol_toggle_preflight cassandra cassandra enable_cassandra_semantic NEFI_ENABLE_CASSANDRA_SEMANTIC '--enable-cassandra-semantic=$(NEFI_ENABLE_CASSANDRA_SEMANTIC)'
assert_protocol_toggle_preflight cql cassandra enable_cassandra_semantic NEFI_ENABLE_CASSANDRA_SEMANTIC '--enable-cassandra-semantic=$(NEFI_ENABLE_CASSANDRA_SEMANTIC)'

echo "[ci] demo protocol validate runner sequences optional protocol checks"
fake_make="$tmp_dir/fake-make"
fake_make_log="$tmp_dir/fake-make.log"
cat >"$fake_make" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

echo "$*" >>"${FAKE_MAKE_LOG:?}"
if [[ "${FAKE_MAKE_REQUIRE_RESOURCE_ENV:-}" == "1" ]]; then
  : "${NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES:?missing agent cpu budget}"
  : "${NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB:?missing agent memory budget}"
  : "${NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES:?missing server cpu budget}"
  : "${NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB:?missing server memory budget}"
fi
if [[ "${FAKE_MAKE_FAIL_TARGET:-}" != "" && " $* " == *" ${FAKE_MAKE_FAIL_TARGET} "* ]]; then
  exit 44
fi
SH
chmod +x "$fake_make"

assert_validate_sequence() {
  local protocol="$1"
  local target_prefix="$2"
  local toggle_protocol="$3"
  local run_soak="$4"
  local out="$tmp_dir/protocol-validate-${protocol}.out"

  : >"$fake_make_log"
  FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL="$protocol" RUN_SOAK="$run_soak" support/scripts/k8s-demo-protocol-validate.sh >"$out"
  python3 - "$fake_make_log" "$target_prefix" "$toggle_protocol" "$run_soak" "$protocol" <<'PY'
import sys

log_path, target_prefix, toggle_protocol, run_soak, protocol = sys.argv[1:]
with open(log_path, "r", encoding="utf-8") as f:
    lines = [line.split() for line in f if line.strip()]
targets = [tokens[0] for tokens in lines]
want = [
    "demo-protocol-enable",
    f"{target_prefix}-up",
    f"{target_prefix}-test",
    f"{target_prefix}-overhead",
]
if run_soak in ("1", "true", "TRUE", "yes", "YES", "on", "ON"):
    want.append(f"{target_prefix}-soak")
want.extend([
    f"{target_prefix}-down",
    "demo-protocol-disable",
])
if targets != want:
    raise SystemExit(f"validate {protocol} targets = {targets!r}, want {want!r}")
for index in (0, len(lines) - 1):
    if f"PROTOCOL={toggle_protocol}" not in lines[index]:
        raise SystemExit(
            f"validate {protocol} line {index} missing PROTOCOL={toggle_protocol}: {lines[index]!r}"
        )
PY
}

assert_validate_sequence sql demo-sql sql 1
assert_validate_sequence postgresql demo-sql sql 1
assert_validate_sequence mysql demo-sql sql 1
assert_validate_sequence mysql-live demo-mysql-live sql 1
assert_validate_sequence kafka demo-kafka kafka 1
assert_validate_sequence kafka-live demo-kafka-live kafka 1
assert_validate_sequence amqp demo-amqp amqp 1
assert_validate_sequence nats demo-nats nats 0
assert_validate_sequence mongo demo-mongo mongo 1
assert_validate_sequence mongodb demo-mongo mongo 1
assert_validate_sequence cassandra demo-cassandra cassandra 1
assert_validate_sequence cql demo-cassandra cassandra 1
assert_validate_sequence cassandra-live demo-cassandra-live cassandra 1
assert_validate_sequence cql-live demo-cassandra-live cassandra 1

: >"$fake_make_log"
if FAKE_MAKE_FAIL_TARGET=demo-kafka-test FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL=kafka RUN_SOAK=0 support/scripts/k8s-demo-protocol-validate.sh >"$tmp_dir/protocol-validate-fail.out" 2>&1; then
  echo "[ci] expected protocol validate runner to return the failed target status" >&2
  exit 1
fi
python3 - "$fake_make_log" <<'PY'
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    targets = [line.split()[0] for line in f if line.strip()]
want_suffix = ["demo-kafka-down", "demo-protocol-disable"]
if targets[-2:] != want_suffix:
    raise SystemExit(f"failed validate cleanup suffix = {targets[-2:]!r}, want {want_suffix!r}")
PY

: >"$fake_make_log"
if FAKE_MAKE_FAIL_TARGET=demo-kafka-down FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL=kafka RUN_SOAK=0 support/scripts/k8s-demo-protocol-validate.sh >"$tmp_dir/protocol-validate-cleanup-fail.out" 2>&1; then
  echo "[ci] expected protocol validate runner to fail when cleanup fails after a successful validation" >&2
  exit 1
fi
python3 - "$fake_make_log" <<'PY'
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    targets = [line.split()[0] for line in f if line.strip()]
if targets[-2:] != ["demo-kafka-down", "demo-protocol-disable"]:
    raise SystemExit(f"cleanup-fail targets = {targets!r}")
PY

echo "[ci] gated protocol validate captures evidence and runs gate check"
: >"$fake_make_log"
FAKE_MAKE_REQUIRE_RESOURCE_ENV=1 FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL=kafka RUN_SOAK=1 LOG="$tmp_dir/gated-kafka.log" NEFI_PROTOCOL_GATE_STALE_PREFLIGHT=0 NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT=0 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 support/scripts/k8s-demo-protocol-gated-validate.sh >"$tmp_dir/protocol-gated-validate.out"
test -f "$tmp_dir/gated-kafka.log"
grep -Fq "[demo] gated validation PASS protocol=kafka" "$tmp_dir/protocol-gated-validate.out"
python3 - "$fake_make_log" <<'PY'
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    targets = [line.split()[0] for line in f if line.strip()]
want = [
    "demo-protocol-validate",
    "protocol-gate-check",
]
if targets != want:
    raise SystemExit(f"gated validate targets = {targets!r}, want {want!r}")
PY

: >"$fake_make_log"
if FAKE_MAKE_REQUIRE_RESOURCE_ENV=1 FAKE_MAKE_FAIL_TARGET=demo-protocol-validate FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL=kafka RUN_SOAK=1 LOG="$tmp_dir/gated-kafka-fail.log" NEFI_PROTOCOL_GATE_STALE_PREFLIGHT=0 NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT=0 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 support/scripts/k8s-demo-protocol-gated-validate.sh >"$tmp_dir/protocol-gated-validate-fail.out" 2>&1; then
  echo "[ci] expected gated protocol validate to return the failed validate status" >&2
  exit 1
fi
grep -Fq "gated validation failed before gate check" "$tmp_dir/protocol-gated-validate-fail.out"
python3 - "$fake_make_log" <<'PY'
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    targets = [line.split()[0] for line in f if line.strip()]
want = ["demo-protocol-validate"]
if targets != want:
    raise SystemExit(f"failed gated validate targets = {targets!r}, want {want!r}")
PY

: >"$fake_make_log"
if FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL=kafka RUN_SOAK=0 LOG="$tmp_dir/gated-kafka-no-soak.log" support/scripts/k8s-demo-protocol-gated-validate.sh >"$tmp_dir/protocol-gated-validate-no-soak.out" 2>&1; then
  echo "[ci] expected gated protocol validate to reject RUN_SOAK=0 before running make" >&2
  exit 1
fi
grep -Fq "RUN_SOAK must be enabled for gated validation" "$tmp_dir/protocol-gated-validate-no-soak.out"
test ! -s "$fake_make_log"

: >"$fake_make_log"
if FAKE_MAKE_LOG="$fake_make_log" MAKE_BIN="$fake_make" PROTOCOL=kafka RUN_SOAK=1 LOG="$tmp_dir/gated-kafka-no-budget.log" support/scripts/k8s-demo-protocol-gated-validate.sh >"$tmp_dir/protocol-gated-validate-no-budget.out" 2>&1; then
  echo "[ci] expected gated protocol validate to reject missing resource budget before running make" >&2
  exit 1
fi
grep -Fq "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES is required for gated validation resource budget evidence" "$tmp_dir/protocol-gated-validate-no-budget.out"
test ! -s "$fake_make_log"

require_invalid_output_mode \
  smoke-expect-sql \
  "NEFI_SMOKE_EXPECT_SQL must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_SQL=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-postgres \
  "NEFI_SMOKE_EXPECT_POSTGRES must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_POSTGRES=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-mysql \
  "NEFI_SMOKE_EXPECT_MYSQL must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_MYSQL=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-kafka \
  "NEFI_SMOKE_EXPECT_KAFKA must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_KAFKA=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-amqp \
  "NEFI_SMOKE_EXPECT_AMQP must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_AMQP=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-nats \
  "NEFI_SMOKE_EXPECT_NATS must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_NATS=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-mongo \
  "NEFI_SMOKE_EXPECT_MONGO must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_MONGO=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  smoke-expect-cassandra \
  "NEFI_SMOKE_EXPECT_CASSANDRA must be 0/1 or true/false" \
  env NEFI_SMOKE_EXPECT_CASSANDRA=bad support/scripts/k8s-smoke-test.sh

require_invalid_output_mode \
  owner-smoke-output \
  "NEFI_OWNER_SMOKE_OUTPUT must be full or summary" \
  env NEFI_OWNER_SMOKE_OUTPUT=bad support/scripts/k8s-owner-smoke-test.sh

require_invalid_output_mode \
  overhead-output \
  "NEFI_OVERHEAD_OUTPUT must be full or summary" \
  env NEFI_OVERHEAD_OUTPUT=bad support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-resource-threshold \
  "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES must be a non-negative number" \
  env NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=bad support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-duration \
  "NEFI_OVERHEAD_DURATION_SECONDS must be a positive integer" \
  env NEFI_OVERHEAD_DURATION_SECONDS=0 support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-drop-threshold \
  "NEFI_OVERHEAD_MAX_DROP_DELTA must be a non-negative integer" \
  env NEFI_OVERHEAD_MAX_DROP_DELTA=-1 support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-expected-connected \
  "NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS must be a positive integer" \
  env NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=0 support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-resource-wait \
  "NEFI_OVERHEAD_RESOURCE_WAIT_SECONDS must be a non-negative integer" \
  env NEFI_OVERHEAD_RESOURCE_WAIT_SECONDS=-1 support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-resource-sample-interval \
  "NEFI_OVERHEAD_RESOURCE_SAMPLE_INTERVAL_SECONDS must be a positive integer" \
  env NEFI_OVERHEAD_RESOURCE_SAMPLE_INTERVAL_SECONDS=0 support/scripts/k8s-overhead-check.sh

require_invalid_output_mode \
  overhead-protocol-context \
  "NEFI_OVERHEAD_PROTOCOL must be a safe label" \
  env NEFI_OVERHEAD_PROTOCOL='bad/protocol' support/scripts/k8s-overhead-check.sh

echo "[ci] overhead script exposes protocol gate telemetry"
require_text support/scripts/k8s-overhead-check.sh 'validate_positive_integer "NEFI_OVERHEAD_DURATION_SECONDS"'
require_text support/scripts/k8s-overhead-check.sh 'validate_nonnegative_integer "NEFI_OVERHEAD_MAX_DROP_DELTA"'
require_text support/scripts/k8s-overhead-check.sh 'NEFI_OVERHEAD_PROTOCOL'
require_text support/scripts/k8s-overhead-check.sh 'NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS'
require_text support/scripts/k8s-overhead-check.sh 'NEFI_OVERHEAD_RESOURCE_WAIT_SECONDS'
require_text support/scripts/k8s-overhead-check.sh 'NEFI_OVERHEAD_RESOURCE_SAMPLE_INTERVAL_SECONDS'
require_text support/scripts/k8s-overhead-check.sh 'fetch_resources_with_wait'
require_text support/scripts/k8s-overhead-check.sh 'aggregate_resource_samples'
require_text support/scripts/k8s-overhead-check.sh '"protocol": protocol_context'
require_text support/scripts/k8s-overhead-check.sh '"protocol": summary["protocol"]'
require_text support/scripts/k8s-overhead-check.sh '"events_filtered"'
require_text support/scripts/k8s-overhead-check.sh '"events_enqueued"'
require_text support/scripts/k8s-overhead-check.sh '"bpf_main_events_submitted"'
require_text support/scripts/k8s-overhead-check.sh '"bpf_grpc_events_submitted"'
require_text support/scripts/k8s-overhead-check.sh '"bpf_ssl_events_submitted"'
require_text support/scripts/k8s-overhead-check.sh 'key + "_per_sec"'
require_text support/scripts/k8s-overhead-check.sh 'resources:agent_sample_missing'
require_text support/scripts/k8s-overhead-check.sh 'resources:server_sample_missing'
require_text support/scripts/k8s-overhead-check.sh 'math.isfinite'
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=base"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=sql"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=mysql-live"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=kafka"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=kafka-live"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=amqp"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=nats"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=mongo"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=cassandra"
require_text support/Makefile "NEFI_OVERHEAD_PROTOCOL=cassandra-live"
require_text support/Makefile "protocol-overhead-compare"
require_text_count_at_least support/Makefile "PROTOCOL is required" 2
require_text support/docs/protocol-expansion-roadmap.ko.md "protocol-overhead-compare"

echo "[ci] overhead resource helpers require finite agent/server samples"
python3 - <<'PY'
import ast
import math
import statistics
from pathlib import Path

text = Path("support/scripts/k8s-overhead-check.sh").read_text(encoding="utf-8")
start = text.index("<<'PY'\n") + len("<<'PY'\n")
end = text.index("\nPY\n", start)
tree = ast.parse(text[start:end], filename="support/scripts/k8s-overhead-check.sh:embedded-python")
wanted = {
    "parse_cpu_millicores",
    "parse_memory_mib",
    "compact_thresholds",
    "resource_failures",
    "resource_samples_ready",
    "aggregate_resource_samples",
}
nodes = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in wanted]
found = {node.name for node in nodes}
missing = wanted - found
if missing:
    raise SystemExit(f"missing overhead helper functions: {sorted(missing)}")
module = ast.Module(body=nodes, type_ignores=[])
ast.fix_missing_locations(module)
namespace = {
    "math": math,
    "statistics": statistics,
    "resource_sample_interval_seconds": 5,
    "resource_thresholds": {
        "agent_cpu_millicores": 250,
        "agent_memory_mib": 256,
        "server_cpu_millicores": 500,
        "server_memory_mib": 512,
    },
}
exec(compile(module, "support/scripts/k8s-overhead-check.sh:helpers", "exec"), namespace)

if namespace["parse_cpu_millicores"]("NaNm") is not None:
    raise SystemExit("NaN CPU sample should be rejected")
if namespace["parse_memory_mib"]("InfinityMi") is not None:
    raise SystemExit("Infinity memory sample should be rejected")

missing_both = namespace["resource_failures"]({"available": True, "pods": {}})
if "resources:agent_sample_missing" not in missing_both:
    raise SystemExit("missing agent sample was not reported")
if "resources:server_sample_missing" not in missing_both:
    raise SystemExit("missing server sample was not reported")

missing_server = namespace["resource_failures"]({
    "available": True,
    "pods": {
        "nefi-agent-a": {
            "role": "agent",
            "node_name": "node-a",
            "cpu_millicores": 40,
            "memory_mib": 89,
        },
    },
})
if "resources:server_sample_missing" not in missing_server:
    raise SystemExit("missing server sample was not reported")

missing_node = namespace["resource_failures"]({
    "available": True,
    "pods": {
        "nefi-agent-a": {
            "role": "agent",
            "cpu_millicores": 40,
            "memory_mib": 89,
        },
        "nefi-server-a": {
            "role": "server",
            "cpu_millicores": 16,
            "memory_mib": 56,
        },
    },
})
if "nefi-agent-a:resource_node_missing" not in missing_node:
    raise SystemExit("missing agent resource node was not reported")

agent_snapshot = {
    "agents": {
        "node-a": {"connected": True},
        "node-b": {"connected": False},
    },
}
complete_samples = {
    "available": True,
    "pods": {
        "nefi-agent-a": {
            "role": "agent",
            "node_name": "node-a",
            "cpu_millicores": 40,
            "memory_mib": 89,
        },
        "nefi-server-a": {
            "role": "server",
            "node_name": "node-a",
            "cpu_millicores": 16,
            "memory_mib": 56,
        },
    },
}
if not namespace["resource_samples_ready"](complete_samples, agent_snapshot):
    raise SystemExit("complete connected-agent resource samples were not accepted")

missing_agent_samples = {
    "available": True,
    "pods": {
        "nefi-server-a": complete_samples["pods"]["nefi-server-a"],
    },
}
if namespace["resource_samples_ready"](missing_agent_samples, agent_snapshot):
    raise SystemExit("missing connected-agent resource samples were accepted")

resource_samples = []
for cpu, memory in ((0, 89), (159, 105), (40, 92)):
    sample = {
        "available": True,
        "pods": {
            name: dict(values)
            for name, values in complete_samples["pods"].items()
        },
    }
    sample["pods"]["nefi-agent-a"].update({
        "cpu_millicores": cpu,
        "memory_mib": memory,
    })
    resource_samples.append(sample)
representative = namespace["aggregate_resource_samples"](resource_samples)
agent_sample = representative["pods"]["nefi-agent-a"]
if agent_sample["cpu_millicores"] != 40 or agent_sample["cpu_millicores_max"] != 159:
    raise SystemExit(f"unexpected aggregate CPU sample: {agent_sample!r}")
if agent_sample["memory_mib"] != 92 or agent_sample["memory_mib_max"] != 105:
    raise SystemExit(f"unexpected aggregate memory sample: {agent_sample!r}")
if agent_sample["sample_count"] != 3 or representative["sample_count"] != 3:
    raise SystemExit(f"unexpected aggregate sample count: {representative!r}")

namespace["resource_thresholds"]["agent_cpu_millicores"] = 100
peak_failures = namespace["resource_failures"](representative)
if "nefi-agent-a:cpu_millicores=159.000>100.000" not in peak_failures:
    raise SystemExit(f"peak CPU budget violation was not reported: {peak_failures!r}")
PY

echo "[ci] protocol overhead compare validates base/canary deltas"
cat >"$tmp_dir/overhead-base.log" <<'JSON'
[overhead] PASS
{
  "protocol": "base",
  "duration_seconds": 60,
  "failures": [],
  "max_drop_delta": 0,
  "verdict": {
    "status": "pass",
    "primary_cause": "none",
    "causes": [],
    "reason": "baseline ok",
    "action": "continue"
  },
  "agents": {
    "before_connected": 1,
    "before_total": 1,
    "before_nodes": ["node-a"],
    "after_connected": 1,
    "after_total": 1,
    "after_nodes": ["node-a"],
    "by_node": {
      "node-a": {
        "connected": true,
        "delta": {
          "events_read": 80,
          "events_filtered": 8,
          "events_enqueued": 72,
          "events_sent": 72,
          "conn_hints_sent": 3,
          "telemetry_sent": 2,
          "events_dropped": 0,
          "conn_hints_dropped": 0,
          "telemetry_dropped": 0,
          "bpf_main_events_submitted": 80,
          "bpf_main_ringbuf_reserve_failed": 0,
          "bpf_grpc_events_submitted": 0,
          "bpf_grpc_ringbuf_reserve_failed": 0,
          "bpf_ssl_events_submitted": 0,
          "bpf_ssl_ringbuf_reserve_failed": 0
        },
        "rates": {
          "events_read_per_sec": 1.333,
          "events_filtered_per_sec": 0.133,
          "events_enqueued_per_sec": 1.2,
          "events_sent_per_sec": 1.2,
          "conn_hints_sent_per_sec": 0.05,
          "telemetry_sent_per_sec": 0.033,
          "bpf_main_events_submitted_per_sec": 1.333,
          "bpf_grpc_events_submitted_per_sec": 0,
          "bpf_ssl_events_submitted_per_sec": 0
        }
      }
    }
  },
  "server_delta": {"hub_client_drops": 0, "store_subscriber_drops": 0},
  "resources": {
    "after": {
      "available": true,
      "pods": {
        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 35, "memory_mib": 88},
        "nefi-server-a": {"role": "server", "cpu_millicores": 15, "memory_mib": 55}
      }
    },
    "failures": [],
    "thresholds": {}
  }
}
JSON
cat >"$tmp_dir/overhead-kafka.log" <<'JSON'
[overhead] PASS
{
  "protocol": "kafka",
  "duration_seconds": 60,
  "failures": [],
  "max_drop_delta": 0,
  "verdict": {
    "status": "pass",
    "primary_cause": "none",
    "causes": [],
    "reason": "candidate ok",
    "action": "continue"
  },
  "agents": {
    "before_connected": 1,
    "before_total": 1,
    "before_nodes": ["node-a"],
    "after_connected": 1,
    "after_total": 1,
    "after_nodes": ["node-a"],
    "by_node": {
      "node-a": {
        "connected": true,
        "delta": {
          "events_read": 100,
          "events_filtered": 10,
          "events_enqueued": 90,
          "events_sent": 90,
          "conn_hints_sent": 4,
          "telemetry_sent": 2,
          "events_dropped": 0,
          "conn_hints_dropped": 0,
          "telemetry_dropped": 0,
          "bpf_main_events_submitted": 100,
          "bpf_main_ringbuf_reserve_failed": 0,
          "bpf_grpc_events_submitted": 0,
          "bpf_grpc_ringbuf_reserve_failed": 0,
          "bpf_ssl_events_submitted": 0,
          "bpf_ssl_ringbuf_reserve_failed": 0
        },
        "rates": {
          "events_read_per_sec": 1.667,
          "events_filtered_per_sec": 0.167,
          "events_enqueued_per_sec": 1.5,
          "events_sent_per_sec": 1.5,
          "conn_hints_sent_per_sec": 0.067,
          "telemetry_sent_per_sec": 0.033,
          "bpf_main_events_submitted_per_sec": 1.667,
          "bpf_grpc_events_submitted_per_sec": 0,
          "bpf_ssl_events_submitted_per_sec": 0
        }
      }
    }
  },
  "server_delta": {"hub_client_drops": 0, "store_subscriber_drops": 0},
  "resources": {
    "after": {
      "available": true,
      "pods": {
        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 40, "memory_mib": 89},
        "nefi-server-a": {"role": "server", "cpu_millicores": 16, "memory_mib": 56}
      }
    },
    "failures": [],
    "thresholds": {}
  }
}
JSON
python3 support/scripts/protocol-overhead-compare.py \
  --baseline "$tmp_dir/overhead-base.log" \
  --candidate "$tmp_dir/overhead-kafka.log" \
  --candidate-protocol kafka \
  --max-agent-cpu-delta-millicores 10 \
  --max-agent-memory-delta-mib 4 \
  --max-server-cpu-delta-millicores 4 \
  --max-server-memory-delta-mib 4 >"$tmp_dir/overhead-compare-pass.out"
grep -Fq "[overhead-compare] PASS" "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"delta": 5.0' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"events_enqueued_per_sec"' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"conn_hints_sent_per_sec"' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"telemetry_sent_per_sec"' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"conn_hints_dropped"' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"telemetry_dropped"' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"max_drop_delta"' "$tmp_dir/overhead-compare-pass.out"
grep -Fq '"hub_client_drops"' "$tmp_dir/overhead-compare-pass.out"

python3 - \
  "$tmp_dir/overhead-base.log" \
  "$tmp_dir/overhead-kafka.log" \
  "$tmp_dir/overhead-base-single-node.log" \
  "$tmp_dir/overhead-kafka-single-node.log" <<'PY'
from copy import deepcopy
import json
from pathlib import Path
import sys

for source_name, destination_name in ((sys.argv[1], sys.argv[3]), (sys.argv[2], sys.argv[4])):
    source = Path(source_name).read_text(encoding="utf-8")
    json_start = source.index("{")
    data = json.loads(source[json_start:])
    data["expected_connected_agents"] = 1
    data["agents"].update({
        "before_total": 2,
        "before_nodes": ["node-a", "node-b"],
        "after_total": 2,
        "after_nodes": ["node-a", "node-b"],
    })
    disconnected = deepcopy(data["agents"]["by_node"]["node-a"])
    disconnected["connected"] = False
    for section in ("delta", "rates"):
        disconnected[section] = {key: 0 for key in disconnected[section]}
    data["agents"]["by_node"]["node-b"] = disconnected
    Path(destination_name).write_text(
        source[:json_start] + json.dumps(data, indent=2) + "\n",
        encoding="utf-8",
    )
PY
python3 support/scripts/protocol-overhead-compare.py \
  --baseline "$tmp_dir/overhead-base-single-node.log" \
  --candidate "$tmp_dir/overhead-kafka-single-node.log" \
  --candidate-protocol kafka >"$tmp_dir/overhead-compare-single-node-pass.out"
grep -Fq "[overhead-compare] PASS" "$tmp_dir/overhead-compare-single-node-pass.out"
grep -Fq '"baseline": 1' "$tmp_dir/overhead-compare-single-node-pass.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-missing-verdict-action.log" <<'PY'
from pathlib import Path
import json
import sys

src, dst = map(Path, sys.argv[1:])
text = src.read_text(encoding="utf-8")
json_start = text.index("{")
data = json.loads(text[json_start:])
data["verdict"].pop("action")
dst.write_text(text[:json_start] + json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-missing-verdict-action.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-missing-verdict-action.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without verdict action evidence" >&2
  exit 1
fi
grep -Fq "candidate verdict.action is missing" "$tmp_dir/overhead-compare-missing-verdict-action.out"

if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka.log" >"$tmp_dir/overhead-compare-missing-candidate-protocol.out" 2>&1; then
  echo "[ci] expected overhead compare to require explicit candidate protocol" >&2
  exit 1
fi
grep -Fq "the following arguments are required: --candidate-protocol" "$tmp_dir/overhead-compare-missing-candidate-protocol.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-sql.log" "$tmp_dir/overhead-mongo.log" "$tmp_dir/overhead-cassandra.log" "$tmp_dir/overhead-cassandra-live.log" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text(encoding="utf-8")
for protocol, dst in (
    ("sql", sys.argv[2]),
    ("mongo", sys.argv[3]),
    ("cassandra", sys.argv[4]),
    ("cassandra-live", sys.argv[5]),
):
    Path(dst).write_text(src.replace('"protocol": "kafka"', f'"protocol": "{protocol}"', 1), encoding="utf-8")
PY
for alias_case in \
  "postgresql:$tmp_dir/overhead-sql.log:sql" \
  "mysql:$tmp_dir/overhead-sql.log:sql" \
  "mongodb:$tmp_dir/overhead-mongo.log:mongo" \
  "cql:$tmp_dir/overhead-cassandra.log:cassandra" \
  "cql-live:$tmp_dir/overhead-cassandra-live.log:cassandra-live"; do
  alias="${alias_case%%:*}"
  rest="${alias_case#*:}"
  candidate_log="${rest%%:*}"
  canonical="${rest#*:}"
  python3 support/scripts/protocol-overhead-compare.py \
    --baseline "$tmp_dir/overhead-base.log" \
    --candidate "$candidate_log" \
    --candidate-protocol "$alias" >"$tmp_dir/overhead-compare-alias-${alias}.out"
  grep -Fq "[overhead-compare] PASS" "$tmp_dir/overhead-compare-alias-${alias}.out"
  grep -Fq "\"candidate_protocol\": \"$canonical\"" "$tmp_dir/overhead-compare-alias-${alias}.out"
done

python3 - "$tmp_dir/overhead-base.log" "$tmp_dir/overhead-base-empty-traffic.log" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text(encoding="utf-8")
for before, after in (
    ('          "events_read": 80,', '          "events_read": 0,'),
    ('          "events_enqueued": 72,', '          "events_enqueued": 0,'),
    ('          "events_sent": 72,', '          "events_sent": 0,'),
    ('          "bpf_main_events_submitted": 80,', '          "bpf_main_events_submitted": 0,'),
    ('          "events_read_per_sec": 1.333,', '          "events_read_per_sec": 0,'),
    ('          "events_enqueued_per_sec": 1.2,', '          "events_enqueued_per_sec": 0,'),
    ('          "events_sent_per_sec": 1.2,', '          "events_sent_per_sec": 0,'),
    ('          "bpf_main_events_submitted_per_sec": 1.333,', '          "bpf_main_events_submitted_per_sec": 0,'),
):
    src = src.replace(before, after)
Path(sys.argv[2]).write_text(src, encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base-empty-traffic.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-empty-baseline.out" 2>&1; then
  echo "[ci] expected overhead compare to reject baseline without positive traffic evidence" >&2
  exit 1
fi
grep -Fq "baseline aggregate delta.events_read is not positive" "$tmp_dir/overhead-compare-empty-baseline.out"
grep -Fq "baseline aggregate rates.events_sent_per_sec is not positive" "$tmp_dir/overhead-compare-empty-baseline.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-empty-traffic.log" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text(encoding="utf-8")
for before, after in (
    ('          "events_read": 100,', '          "events_read": 0,'),
    ('          "events_enqueued": 90,', '          "events_enqueued": 0,'),
    ('          "events_sent": 90,', '          "events_sent": 0,'),
    ('          "bpf_main_events_submitted": 100,', '          "bpf_main_events_submitted": 0,'),
    ('          "events_read_per_sec": 1.667,', '          "events_read_per_sec": 0,'),
    ('          "events_enqueued_per_sec": 1.5,', '          "events_enqueued_per_sec": 0,'),
    ('          "events_sent_per_sec": 1.5,', '          "events_sent_per_sec": 0,'),
    ('          "bpf_main_events_submitted_per_sec": 1.667,', '          "bpf_main_events_submitted_per_sec": 0,'),
):
    src = src.replace(before, after)
Path(sys.argv[2]).write_text(src, encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-empty-traffic.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-empty-candidate.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without positive traffic evidence" >&2
  exit 1
fi
grep -Fq "candidate aggregate delta.events_enqueued is not positive" "$tmp_dir/overhead-compare-empty-candidate.out"
grep -Fq "candidate aggregate rates.bpf_main_events_submitted_per_sec is not positive" "$tmp_dir/overhead-compare-empty-candidate.out"

python3 - "$tmp_dir/overhead-base.log" "$tmp_dir/overhead-base-missing-schema.log" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('  "max_drop_delta": 0,\n', '', 1)
    .replace('          "conn_hints_sent_per_sec": 0.05,\n', '', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base-missing-schema.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-missing-baseline-schema.out" 2>&1; then
  echo "[ci] expected overhead compare to reject baseline without full schema evidence" >&2
  exit 1
fi
grep -Fq "baseline max_drop_delta is missing or not numeric" "$tmp_dir/overhead-compare-missing-baseline-schema.out"
grep -Fq "baseline agent node-a rates.conn_hints_sent_per_sec is missing or not numeric" "$tmp_dir/overhead-compare-missing-baseline-schema.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-missing-agent-counts.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
dst.write_text(
    src.read_text(encoding="utf-8")
    .replace('    "after_connected": 1,\n', '', 1)
    .replace('    "after_total": 1,\n', '    "after_total": 0,\n', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-missing-agent-counts.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-missing-agent-counts.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without agent connection count schema" >&2
  exit 1
fi
grep -Fq "candidate agents.after_connected is missing or not a non-negative integer" "$tmp_dir/overhead-compare-missing-agent-counts.out"
grep -Fq "candidate agents.after_total is not positive" "$tmp_dir/overhead-compare-missing-agent-counts.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-agent-node-count-mismatch.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
dst.write_text(
    src.read_text(encoding="utf-8")
    .replace('    "after_connected": 1,\n', '    "after_connected": 2,\n', 1)
    .replace('    "after_total": 1,\n', '    "after_total": 2,\n', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-agent-node-count-mismatch.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-agent-node-count-mismatch.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without full agent node coverage" >&2
  exit 1
fi
grep -Fq "candidate agents.by_node count=1, want after_total=2" "$tmp_dir/overhead-compare-agent-node-count-mismatch.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-missing-server-delta.log" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '  "server_delta": {"hub_client_drops": 0, "store_subscriber_drops": 0},\n',
        '  "server_delta": {"hub_client_drops": 0},\n',
        1,
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-missing-server-delta.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-missing-candidate-server-delta.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without server drop evidence" >&2
  exit 1
fi
grep -Fq "candidate server_delta.store_subscriber_drops is missing or not numeric" "$tmp_dir/overhead-compare-missing-candidate-server-delta.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-nonfinite.log" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('          "events_read": 100,', '          "events_read": NaN,', 1)
    .replace('          "events_read_per_sec": 1.667,', '          "events_read_per_sec": "Infinity",', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-nonfinite.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-nonfinite.out" 2>&1; then
  echo "[ci] expected overhead compare to reject non-finite numeric evidence" >&2
  exit 1
fi
grep -Fq "candidate agent node-a delta.events_read is missing or not numeric" "$tmp_dir/overhead-compare-nonfinite.out"
grep -Fq "candidate agent node-a rates.events_read_per_sec is missing or not numeric" "$tmp_dir/overhead-compare-nonfinite.out"

if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol amqp >"$tmp_dir/overhead-compare-protocol.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate protocol mismatch" >&2
  exit 1
fi
grep -Fq "candidate protocol='kafka', want 'amqp'" "$tmp_dir/overhead-compare-protocol.out"

if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol bad >"$tmp_dir/overhead-compare-unsupported-expected.out" 2>&1; then
  echo "[ci] expected overhead compare to reject unsupported expected candidate protocol" >&2
  exit 1
fi
grep -Fq "candidate expected protocol='bad' is unsupported" "$tmp_dir/overhead-compare-unsupported-expected.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-unknown.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
dst.write_text(src.read_text(encoding="utf-8").replace('"protocol": "kafka"', '"protocol": "unknown"', 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-unknown.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-unsupported-summary.out" 2>&1; then
  echo "[ci] expected overhead compare to reject unsupported summary protocol" >&2
  exit 1
fi
grep -Fq "candidate protocol='unknown' is unsupported" "$tmp_dir/overhead-compare-unsupported-summary.out"

python3 - "$tmp_dir/overhead-base.log" "$tmp_dir/overhead-base-sql.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
dst.write_text(src.read_text(encoding="utf-8").replace('"protocol": "base"', '"protocol": "sql"', 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base-sql.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-baseline.out" 2>&1; then
  echo "[ci] expected overhead compare to reject baseline protocol mismatch" >&2
  exit 1
fi
grep -Fq "baseline protocol='sql', want 'base'" "$tmp_dir/overhead-compare-baseline.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-30s.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
dst.write_text(src.read_text(encoding="utf-8").replace('"duration_seconds": 60', '"duration_seconds": 30', 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-30s.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-duration.out" 2>&1; then
  echo "[ci] expected overhead compare to reject duration mismatch" >&2
  exit 1
fi
grep -Fq "duration_seconds mismatch: baseline=60, candidate=30" "$tmp_dir/overhead-compare-duration.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-drop-threshold.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
dst.write_text(src.read_text(encoding="utf-8").replace('"max_drop_delta": 0', '"max_drop_delta": 1', 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-drop-threshold.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-drop-threshold.out" 2>&1; then
  echo "[ci] expected overhead compare to reject drop threshold mismatch" >&2
  exit 1
fi
grep -Fq "max_drop_delta mismatch: baseline=0, candidate=1" "$tmp_dir/overhead-compare-drop-threshold.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-agent-count-mismatch.log" <<'PY'
from pathlib import Path
import copy
import json
import sys

src, dst = map(Path, sys.argv[1:])
text = src.read_text(encoding="utf-8")
json_start = text.index("{")
data = json.loads(text[json_start:])
data["agents"]["before_connected"] = 2
data["agents"]["before_total"] = 2
data["agents"]["before_nodes"] = ["node-a", "node-b"]
data["agents"]["after_connected"] = 2
data["agents"]["after_total"] = 2
data["agents"]["after_nodes"] = ["node-a", "node-b"]
data["agents"]["by_node"]["node-b"] = copy.deepcopy(data["agents"]["by_node"]["node-a"])
data["resources"]["after"]["pods"]["nefi-agent-b"] = {
    "role": "agent",
    "node_name": "node-b",
    "cpu_millicores": 38,
    "memory_mib": 87,
}
dst.write_text(text[:json_start] + json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-agent-count-mismatch.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-agent-count-mismatch.out" 2>&1; then
  echo "[ci] expected overhead compare to reject baseline/candidate agent count mismatch" >&2
  exit 1
fi
grep -Fq "agent after_total mismatch: baseline=1, candidate=2" "$tmp_dir/overhead-compare-agent-count-mismatch.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-agent-node-set-mismatch.log" <<'PY'
from pathlib import Path
import json
import sys

src, dst = map(Path, sys.argv[1:])
text = src.read_text(encoding="utf-8")
json_start = text.index("{")
data = json.loads(text[json_start:])
data["agents"]["before_nodes"] = ["node-b"]
data["agents"]["after_nodes"] = ["node-b"]
data["agents"]["by_node"]["node-b"] = data["agents"]["by_node"].pop("node-a")
dst.write_text(text[:json_start] + json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-agent-node-set-mismatch.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-agent-node-set-mismatch.out" 2>&1; then
  echo "[ci] expected overhead compare to reject baseline/candidate agent node set mismatch" >&2
  exit 1
fi
grep -Fq "agent node set mismatch: baseline=['node-a'], candidate=['node-b']" "$tmp_dir/overhead-compare-agent-node-set-mismatch.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-no-resources.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
old = '''  "resources": {
    "after": {
      "available": true,
      "pods": {
        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 40, "memory_mib": 89},
        "nefi-server-a": {"role": "server", "cpu_millicores": 16, "memory_mib": 56}
      }
    },
    "failures": [],
    "thresholds": {}
  }'''
new = '''  "resources": {
    "after": {"available": false},
    "failures": [],
    "thresholds": {}
  }'''
text = src.read_text(encoding="utf-8")
if old not in text:
    raise SystemExit("candidate resource fixture block not found")
dst.write_text(text.replace(old, new, 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-no-resources.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-no-resources.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without resource samples" >&2
  exit 1
fi
grep -Fq "candidate resources.after is unavailable" "$tmp_dir/overhead-compare-no-resources.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-agent-resource-count-mismatch.log" <<'PY'
from pathlib import Path
import copy
import json
import sys

src, dst = map(Path, sys.argv[1:])
text = src.read_text(encoding="utf-8")
json_start = text.index("{")
data = json.loads(text[json_start:])
data["agents"]["before_connected"] = 2
data["agents"]["before_total"] = 2
data["agents"]["before_nodes"] = ["node-a", "node-b"]
data["agents"]["after_connected"] = 2
data["agents"]["after_total"] = 2
data["agents"]["after_nodes"] = ["node-a", "node-b"]
data["agents"]["by_node"]["node-b"] = copy.deepcopy(data["agents"]["by_node"]["node-a"])
dst.write_text(text[:json_start] + json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-agent-resource-count-mismatch.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-agent-resource-count-mismatch.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without full agent resource coverage" >&2
  exit 1
fi
grep -Fq "candidate resources.after.pods agent sample count=1, want after_total=2" "$tmp_dir/overhead-compare-agent-resource-count-mismatch.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-agent-resource-node-mismatch.log" <<'PY'
from pathlib import Path
import json
import sys

src, dst = map(Path, sys.argv[1:])
text = src.read_text(encoding="utf-8")
json_start = text.index("{")
data = json.loads(text[json_start:])
data["resources"]["after"]["pods"]["nefi-agent-a"]["node_name"] = "node-b"
dst.write_text(text[:json_start] + json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-agent-resource-node-mismatch.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-agent-resource-node-mismatch.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate with wrong agent resource node evidence" >&2
  exit 1
fi
grep -Fq "candidate resources.after.pods agent node set=['node-b'], want after_nodes=['node-a']" "$tmp_dir/overhead-compare-agent-resource-node-mismatch.out"

python3 - "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-no-server-resource.log" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
old = '        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 40, "memory_mib": 89},\n        "nefi-server-a": {"role": "server", "cpu_millicores": 16, "memory_mib": 56}'
new = '        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 40, "memory_mib": 89}'
text = src.read_text(encoding="utf-8")
if old not in text:
    raise SystemExit("candidate server resource fixture block not found")
dst.write_text(text.replace(old, new, 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka-no-server-resource.log" --candidate-protocol kafka >"$tmp_dir/overhead-compare-no-server-resource.out" 2>&1; then
  echo "[ci] expected overhead compare to reject candidate without server resource sample" >&2
  exit 1
fi
grep -Fq "candidate resources.after.pods has no server sample" "$tmp_dir/overhead-compare-no-server-resource.out"

if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol kafka --max-agent-cpu-delta-millicores 4 >"$tmp_dir/overhead-compare-cpu.out" 2>&1; then
  echo "[ci] expected overhead compare to reject CPU delta over budget" >&2
  exit 1
fi
grep -Fq "resource agent_cpu_millicores.delta=5.000" "$tmp_dir/overhead-compare-cpu.out"

python3 - "$tmp_dir/overhead-base.log" "$tmp_dir/overhead-base-two-node.log" "$tmp_dir/overhead-kafka.log" "$tmp_dir/overhead-kafka-two-node.log" <<'PY'
from pathlib import Path
import copy
import json
import sys

base_src, base_dst, candidate_src, candidate_dst = map(Path, sys.argv[1:])

def load(path):
    text = path.read_text(encoding="utf-8")
    json_start = text.index("{")
    return text[:json_start], json.loads(text[json_start:])

def add_node(data, cpu_a, cpu_b):
    data["agents"]["before_connected"] = 2
    data["agents"]["before_total"] = 2
    data["agents"]["before_nodes"] = ["node-a", "node-b"]
    data["agents"]["after_connected"] = 2
    data["agents"]["after_total"] = 2
    data["agents"]["after_nodes"] = ["node-a", "node-b"]
    data["agents"]["by_node"]["node-b"] = copy.deepcopy(data["agents"]["by_node"]["node-a"])
    data["resources"]["after"]["pods"]["nefi-agent-a"]["cpu_millicores"] = cpu_a
    data["resources"]["after"]["pods"]["nefi-agent-b"] = {
        "role": "agent",
        "node_name": "node-b",
        "cpu_millicores": cpu_b,
        "memory_mib": 87,
    }

base_prefix, base = load(base_src)
candidate_prefix, candidate = load(candidate_src)
add_node(base, cpu_a=100, cpu_b=10)
add_node(candidate, cpu_a=101, cpu_b=50)
base_dst.write_text(base_prefix + json.dumps(base, indent=2) + "\n", encoding="utf-8")
candidate_dst.write_text(candidate_prefix + json.dumps(candidate, indent=2) + "\n", encoding="utf-8")
PY
if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base-two-node.log" --candidate "$tmp_dir/overhead-kafka-two-node.log" --candidate-protocol kafka --max-agent-cpu-delta-millicores 20 >"$tmp_dir/overhead-compare-cpu-by-node.out" 2>&1; then
  echo "[ci] expected overhead compare to reject per-node CPU delta over budget" >&2
  exit 1
fi
grep -Fq "resource agent_cpu_millicores.delta=40.000" "$tmp_dir/overhead-compare-cpu-by-node.out"
grep -Fq '"node": "node-b"' "$tmp_dir/overhead-compare-cpu-by-node.out"

if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol kafka --max-agent-cpu-delta-millicores -1 >"$tmp_dir/overhead-compare-negative-threshold.out" 2>&1; then
  echo "[ci] expected overhead compare to reject negative resource threshold" >&2
  exit 1
fi
grep -Fq "argument --max-agent-cpu-delta-millicores: must be a non-negative finite number" "$tmp_dir/overhead-compare-negative-threshold.out"

if python3 support/scripts/protocol-overhead-compare.py --baseline "$tmp_dir/overhead-base.log" --candidate "$tmp_dir/overhead-kafka.log" --candidate-protocol kafka --max-agent-memory-delta-mib NaN >"$tmp_dir/overhead-compare-nan-threshold.out" 2>&1; then
  echo "[ci] expected overhead compare to reject non-finite resource threshold" >&2
  exit 1
fi
grep -Fq "argument --max-agent-memory-delta-mib: must be a non-negative finite number" "$tmp_dir/overhead-compare-nan-threshold.out"

require_invalid_output_mode \
  soak-smoke-output \
  "NEFI_SOAK_SMOKE_OUTPUT must be full or summary" \
  env NEFI_SOAK_SMOKE_OUTPUT=bad support/scripts/k8s-soak-test.sh

require_invalid_output_mode \
  soak-overhead-output \
  "NEFI_SOAK_OVERHEAD_OUTPUT must be full or summary" \
  env NEFI_SOAK_OVERHEAD_OUTPUT=bad support/scripts/k8s-soak-test.sh

require_invalid_output_mode \
  soak-overhead-protocol \
  "NEFI_SOAK_OVERHEAD_PROTOCOL must be a safe label" \
  env NEFI_SOAK_OVERHEAD_PROTOCOL='bad/protocol' support/scripts/k8s-soak-test.sh

require_invalid_output_mode \
  soak-duration \
  "NEFI_SOAK_DURATION_SECONDS must be a positive integer" \
  env NEFI_SOAK_DURATION_SECONDS=bad support/scripts/k8s-soak-test.sh

require_invalid_output_mode \
  soak-drop-threshold \
  "NEFI_SOAK_MAX_DROP_DELTA must be a non-negative integer" \
  env NEFI_SOAK_MAX_DROP_DELTA=-1 support/scripts/k8s-soak-test.sh

require_invalid_output_mode \
  soak-overhead-resource-threshold \
  "NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB must be a non-negative number" \
  env NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=bad support/scripts/k8s-soak-test.sh

echo "[ci] soak script forwards protocol overhead context"
require_text support/scripts/k8s-soak-test.sh 'validate_positive_integer "NEFI_SOAK_DURATION_SECONDS"'
require_text support/scripts/k8s-soak-test.sh 'validate_nonnegative_integer "NEFI_SOAK_MAX_DROP_DELTA"'
require_text support/scripts/k8s-soak-test.sh 'NEFI_SOAK_OVERHEAD_PROTOCOL'
require_text support/scripts/k8s-soak-test.sh 'NEFI_OVERHEAD_PROTOCOL="$OVERHEAD_PROTOCOL"'
require_text support/scripts/k8s-soak-test.sh 'NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU_MILLICORES"'
require_text support/scripts/k8s-soak-test.sh 'NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$MAX_AGENT_MEMORY_MIB"'
require_text support/scripts/k8s-soak-test.sh 'NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$MAX_SERVER_CPU_MILLICORES"'
require_text support/scripts/k8s-soak-test.sh 'NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$MAX_SERVER_MEMORY_MIB"'
require_text support/scripts/k8s-soak-test.sh '"resource_thresholds"'
require_text support/scripts/k8s-soak-test.sh 'print_soak_summary'
require_text support/scripts/k8s-soak-test.sh '"restart_check"'
require_text support/scripts/k8s-soak-test.sh '"expectations"'
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=base"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=sql"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=mysql-live"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=kafka"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=kafka-live"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=amqp"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=nats"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=mongo"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=cassandra"
require_text support/Makefile "NEFI_SOAK_OVERHEAD_PROTOCOL=cassandra-live"

echo "[ci] protocol gate checker validates canary evidence"
cat >"$tmp_dir/protocol-gate-valid.log" <<'LOG'
[smoke] PASS
{
  "checks": {
    "events_payload_clean": true,
    "events_semantic_attributes_clean": true,
    "events_semantic_fields_clean": true,
    "events_path_fields_clean": true,
    "semantic_status_codes_consistent": true,
    "kafka_status_codes_sane": true,
    "websocket_payload_clean": true,
    "kafka_latency_ok": true,
    "unexpected_edges": 0,
    "unexpected_nodes": 0
  },
  "topology_window_sec": 120,
  "edge_latency_window_sec": 120,
  "event_semantic_protocol_counts": {"kafka": 216},
  "event_semantic_operation_counts": {
    "kafka": {"FETCH": 108, "PRODUCE": 108}
  },
  "topology_protocol_counts": {"kafka": 3},
  "optional_protocol_expectations": {"kafka": true},
  "optional_protocol_window": {
    "kafka": {
      "state": "expected_semantic_events",
      "semantic_event_count": 216,
      "topology_edge_count": 3
    }
  },
  "missing_expected_optional_protocols": {},
  "unexpected_optional_api_events": {},
  "stale_optional_topology_edges": {},
  "kafka_latency": {
    "sample_count": 3,
    "sample_limit": 1000,
    "total_latency_samples": 3,
    "samples_truncated": false,
    "matched_events": 6,
    "scanned_events": 12,
    "scan_limit": 5000,
    "scan_limited": false,
    "window_sec": 120,
    "avg_latency_ms": 3.5,
    "p50_ms": 3.0,
    "p95_ms": 5.0,
    "p99_ms": 5.5,
    "method_summary_count": 1,
    "method_summary_limit": 8,
    "method_summaries_truncated": false,
    "methods": [
      {
        "protocol": "kafka",
        "method": "PRODUCE",
        "path": "topic:nefi-demo",
        "attributes": {"api": "PRODUCE", "direction": "producer", "topic": "nefi-demo", "status": "OK"},
        "total": 3,
        "status_counts": [{"status": 0, "count": 3}]
      }
    ]
  },
  "semantic_status_code_violations": [],
  "observation_contract_version": 1,
  "observation_contract_violations": [],
  "kafka_status_code_violations": []
}
[overhead] PASS
{
  "protocol": "kafka",
  "duration_seconds": 60,
  "failures": [],
  "max_drop_delta": 0,
  "verdict": {
    "status": "pass",
    "primary_cause": "none",
    "causes": [],
    "reason": "No drop, reserve failure, resource budget, gRPC uprobe, or server backpressure failure was observed.",
    "action": "Continue canary or promotion validation for this protocol context."
  },
  "agents": {
    "before_connected": 1,
    "before_total": 1,
    "before_nodes": ["node-a"],
    "after_connected": 1,
    "after_total": 1,
    "after_nodes": ["node-a"],
    "by_node": {
      "node-a": {
        "connected": true,
        "delta": {
          "events_read": 100,
          "events_filtered": 10,
          "events_enqueued": 90,
          "events_sent": 90,
          "conn_hints_sent": 4,
          "telemetry_sent": 2,
          "events_dropped": 0,
          "conn_hints_dropped": 0,
          "telemetry_dropped": 0,
          "bpf_main_events_submitted": 100,
          "bpf_main_ringbuf_reserve_failed": 0,
          "bpf_grpc_events_submitted": 0,
          "bpf_grpc_ringbuf_reserve_failed": 0,
          "bpf_ssl_events_submitted": 0,
          "bpf_ssl_ringbuf_reserve_failed": 0
        },
        "rates": {
          "events_read_per_sec": 1.667,
          "events_filtered_per_sec": 0.167,
          "events_enqueued_per_sec": 1.5,
          "events_sent_per_sec": 1.5,
          "conn_hints_sent_per_sec": 0.067,
          "telemetry_sent_per_sec": 0.033,
          "bpf_main_events_submitted_per_sec": 1.667,
          "bpf_grpc_events_submitted_per_sec": 0,
          "bpf_ssl_events_submitted_per_sec": 0
        }
      }
    }
  },
  "server_delta": {"hub_client_drops": 0, "store_subscriber_drops": 0},
  "resources": {
    "after": {
      "available": true,
      "pods": {
        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 40, "memory_mib": 89},
        "nefi-server-a": {"role": "server", "cpu_millicores": 16, "memory_mib": 56}
      }
    },
    "failures": [],
    "thresholds": {
      "agent_cpu_millicores": 250,
      "agent_memory_mib": 256,
      "server_cpu_millicores": 500,
      "server_memory_mib": 512
    }
  }
}
[soak] summary
{
  "status": "pass",
  "protocol": "kafka",
  "duration_seconds": 60,
  "failures": [],
  "max_drop_delta": 0,
  "overhead": {
    "protocol": "kafka",
    "resource_thresholds": {
      "agent_cpu_millicores": 250,
      "agent_memory_mib": 256,
      "server_cpu_millicores": 500,
      "server_memory_mib": 512
    }
  },
  "restart_check": {"checked_pods": 2, "checked_containers": 2, "identity_checked": true, "failures": []},
  "smoke": {"enabled": true, "expectations": {"kafka": true}}
}
[demo] protocol cleanup summary
{
  "kind": "protocol_cleanup",
  "protocol": "kafka",
  "config_key": "enable_kafka_semantic",
  "config_value": "false",
  "config_disabled": true,
  "namespace": "nefi",
  "daemonset": "nefi-agent",
  "container": "nefi-agent",
  "configmap": "nefi-agent-config",
  "agent_label_selector": "app=nefi-agent",
  "agent_bpf_protocol_filter_checked": true,
  "agent_bpf_protocol_filter_expected": "HTTP,HTTP2,DNS,Redis",
  "agent_bpf_protocol_filter_default": true,
  "agent_bpf_protocol_filters": {"nefi-agent-a": "HTTP,HTTP2,DNS,Redis"},
  "agent_bpf_protocol_filter_errors": [],
  "failures": []
}
LOG
python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-valid.log" >"$tmp_dir/protocol-gate-valid.out"
grep -Fq "[protocol-gate] PASS protocol=kafka" "$tmp_dir/protocol-gate-valid.out"
grep -Fq "operations={kafka:{FETCH:108, PRODUCE:108}}" "$tmp_dir/protocol-gate-valid.out"
grep -Fq "details={kafka:PRODUCE[api,direction,topic,status] latency(avg:3.5,p50:3,p95:5,p99:5.5)}" "$tmp_dir/protocol-gate-valid.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-truncated-detail-valid.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('    "total_latency_samples": 3,\n    "samples_truncated": false,\n', '    "total_latency_samples": 4,\n    "samples_truncated": true,\n')
    .replace('    "method_summary_count": 1,\n    "method_summary_limit": 8,\n    "method_summaries_truncated": false,\n', '    "method_summary_count": 9,\n    "method_summary_limit": 8,\n    "method_summaries_truncated": true,\n'),
    encoding="utf-8",
)
PY
python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-truncated-detail-valid.log" >"$tmp_dir/protocol-gate-truncated-detail-valid.out"
grep -Fq "[protocol-gate] PASS protocol=kafka" "$tmp_dir/protocol-gate-truncated-detail-valid.out"

if python3 support/scripts/protocol-gate-check.py --protocol kafka --max-drop-delta -1 --log "$tmp_dir/protocol-gate-valid.log" >"$tmp_dir/protocol-gate-negative-drop-threshold.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject negative drop threshold" >&2
  exit 1
fi
grep -Fq "argument --max-drop-delta: must be a non-negative integer" "$tmp_dir/protocol-gate-negative-drop-threshold.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-overhead-telemetry.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('          "events_read": 100,\n', '').replace('          "events_read_per_sec": 1.667,\n', ''),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-overhead-telemetry.log" >"$tmp_dir/protocol-gate-missing-overhead-telemetry.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject overhead summary without telemetry schema evidence" >&2
  exit 1
fi
grep -Fq "overhead agent node-a delta.events_read is missing" "$tmp_dir/protocol-gate-missing-overhead-telemetry.out"
grep -Fq "overhead agent node-a rates.events_read_per_sec is missing" "$tmp_dir/protocol-gate-missing-overhead-telemetry.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-overhead-zero-duration.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('"duration_seconds": 60,\n  "failures": [],', '"duration_seconds": 0,\n  "failures": [],', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-overhead-zero-duration.log" >"$tmp_dir/protocol-gate-overhead-zero-duration.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject overhead summary without positive duration" >&2
  exit 1
fi
grep -Fq "overhead duration_seconds is not positive" "$tmp_dir/protocol-gate-overhead-zero-duration.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-overhead-drop-schema.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('  "max_drop_delta": 0,\n  "verdict": {', '  "verdict": {', 1)
    .replace('  "server_delta": {"hub_client_drops": 0, "store_subscriber_drops": 0},\n', '  "server_delta": {"store_subscriber_drops": 0},\n', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-overhead-drop-schema.log" >"$tmp_dir/protocol-gate-missing-overhead-drop-schema.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject overhead summary without drop summary schema evidence" >&2
  exit 1
fi
grep -Fq "overhead max_drop_delta is missing or not numeric" "$tmp_dir/protocol-gate-missing-overhead-drop-schema.out"
grep -Fq "overhead server_delta.hub_client_drops is missing or not numeric" "$tmp_dir/protocol-gate-missing-overhead-drop-schema.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-empty-overhead-traffic.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
for before, after in (
    ('          "events_read": 100,', '          "events_read": 0,'),
    ('          "events_enqueued": 90,', '          "events_enqueued": 0,'),
    ('          "events_sent": 90,', '          "events_sent": 0,'),
    ('          "bpf_main_events_submitted": 100,', '          "bpf_main_events_submitted": 0,'),
    ('          "events_read_per_sec": 1.667,', '          "events_read_per_sec": 0,'),
    ('          "events_enqueued_per_sec": 1.5,', '          "events_enqueued_per_sec": 0,'),
    ('          "events_sent_per_sec": 1.5,', '          "events_sent_per_sec": 0,'),
    ('          "bpf_main_events_submitted_per_sec": 1.667,', '          "bpf_main_events_submitted_per_sec": 0,'),
):
    src = src.replace(before, after)
Path(sys.argv[2]).write_text(src, encoding="utf-8")
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-empty-overhead-traffic.log" >"$tmp_dir/protocol-gate-empty-overhead-traffic.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject overhead summary without positive traffic evidence" >&2
  exit 1
fi
grep -Fq "overhead aggregate delta.events_read is not positive" "$tmp_dir/protocol-gate-empty-overhead-traffic.out"
grep -Fq "overhead aggregate delta.events_enqueued is not positive" "$tmp_dir/protocol-gate-empty-overhead-traffic.out"
grep -Fq "overhead aggregate rates.events_sent_per_sec is not positive" "$tmp_dir/protocol-gate-empty-overhead-traffic.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-status-count.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '        "status_counts": [{"status": 0, "count": 3}]\n',
        '        "status_counts": []\n',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-status-count.log" >"$tmp_dir/protocol-gate-missing-status-count.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject latency detail without status_counts evidence" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency.methods[] lacks kafka required operation/status/attributes evidence" "$tmp_dir/protocol-gate-missing-status-count.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-wrong-detail-operation.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '        "method": "PRODUCE",\n',
        '        "method": "UNKNOWN",\n',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-wrong-detail-operation.log" >"$tmp_dir/protocol-gate-wrong-detail-operation.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject latency detail without required operation evidence" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency.methods[] lacks kafka required operation/status/attributes evidence" "$tmp_dir/protocol-gate-wrong-detail-operation.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-detail-attributes.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '        "attributes": {"api": "PRODUCE", "direction": "producer", "topic": "nefi-demo", "status": "OK"},\n',
        '',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-detail-attributes.log" >"$tmp_dir/protocol-gate-missing-detail-attributes.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject latency detail without attribute evidence" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency.methods[] lacks kafka required operation/status/attributes evidence" "$tmp_dir/protocol-gate-missing-detail-attributes.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-p50.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('    "p50_ms": 3.0,\n', ''),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-p50.log" >"$tmp_dir/protocol-gate-missing-p50.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject latency detail without p50 evidence" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency lacks edge latency summary evidence" "$tmp_dir/protocol-gate-missing-p50.out"
grep -Fq "smoke kafka_latency.p50_ms is missing or not positive" "$tmp_dir/protocol-gate-missing-p50.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-nonmonotonic-percentiles.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('    "p50_ms": 3.0,\n    "p95_ms": 5.0,\n', '    "p50_ms": 6.0,\n    "p95_ms": 5.0,\n'),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-nonmonotonic-percentiles.log" >"$tmp_dir/protocol-gate-nonmonotonic-percentiles.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject non-monotonic latency percentiles" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency lacks edge latency summary evidence" "$tmp_dir/protocol-gate-nonmonotonic-percentiles.out"
grep -Fq "smoke kafka_latency.p50_ms=6 exceeds p95_ms=5" "$tmp_dir/protocol-gate-nonmonotonic-percentiles.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-total-samples.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('    "total_latency_samples": 3,\n', ''),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-total-samples.log" >"$tmp_dir/protocol-gate-missing-total-samples.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject latency detail without total sample evidence" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency lacks edge latency summary evidence" "$tmp_dir/protocol-gate-missing-total-samples.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-matched-events.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('    "matched_events": 6,\n', ''),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-matched-events.log" >"$tmp_dir/protocol-gate-missing-matched-events.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject latency detail without matched event evidence" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency lacks edge latency summary evidence" "$tmp_dir/protocol-gate-missing-matched-events.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-total-samples-exceed-matched.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('    "matched_events": 6,\n', '    "matched_events": 2,\n'),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-total-samples-exceed-matched.log" >"$tmp_dir/protocol-gate-total-samples-exceed-matched.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject total latency samples above matched events" >&2
  exit 1
fi
grep -Fq "smoke kafka_latency lacks edge latency summary evidence" "$tmp_dir/protocol-gate-total-samples-exceed-matched.out"
grep -Fq "smoke kafka_latency.total_latency_samples=3 exceeds matched_events=2" "$tmp_dir/protocol-gate-total-samples-exceed-matched.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-operation-count.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '  "event_semantic_operation_counts": {\n    "kafka": {"FETCH": 108, "PRODUCE": 108}\n  },\n',
        '  "event_semantic_operation_counts": {\n    "kafka": {"FETCH": 108, "PRODUCE": 0}\n  },\n',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-operation-count.log" >"$tmp_dir/protocol-gate-missing-operation-count.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject missing semantic operation evidence" >&2
  exit 1
fi
grep -Fq "smoke event_semantic_operation_counts.kafka.PRODUCE is not positive" "$tmp_dir/protocol-gate-missing-operation-count.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-stale.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '"stale_optional_topology_edges": {}',
        '"stale_optional_topology_edges": {"nats": {"state": "stale_topology_window"}}',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-stale.log" >"$tmp_dir/protocol-gate-stale.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject stale optional topology edges" >&2
  exit 1
fi
grep -Fq "smoke stale_optional_topology_edges is not empty" "$tmp_dir/protocol-gate-stale.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-overhead-mismatch.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('"protocol": "kafka",\n  "duration_seconds": 60', '"protocol": "amqp",\n  "duration_seconds": 60', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-overhead-mismatch.log" >"$tmp_dir/protocol-gate-overhead-mismatch.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject overhead protocol mismatch" >&2
  exit 1
fi
grep -Fq "overhead protocol='amqp', want 'kafka'" "$tmp_dir/protocol-gate-overhead-mismatch.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-unexpected-edge.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('"unexpected_edges": 0', '"unexpected_edges": 1'),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-unexpected-edge.log" >"$tmp_dir/protocol-gate-unexpected-edge.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject unexpected topology edges" >&2
  exit 1
fi
grep -Fq "smoke check unexpected_edges=1, want 0" "$tmp_dir/protocol-gate-unexpected-edge.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-semantic-status-bad.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('"semantic_status_codes_consistent": true', '"semantic_status_codes_consistent": false'),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-semantic-status-bad.log" >"$tmp_dir/protocol-gate-semantic-status-bad.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject inconsistent semantic status/code checks" >&2
  exit 1
fi
grep -Fq "smoke check semantic_status_codes_consistent is not true" "$tmp_dir/protocol-gate-semantic-status-bad.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-semantic-status-violation.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '"semantic_status_code_violations": []',
        '"semantic_status_code_violations": [{"semantic_status": "ERROR_404", "semantic_status_code": 200}, {"semantic_protocol": "amqp", "semantic_status_code": -2}]',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-semantic-status-violation.log" >"$tmp_dir/protocol-gate-semantic-status-violation.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject semantic status/code violations" >&2
  exit 1
fi
grep -Fq "smoke semantic_status_code_violations is not empty" "$tmp_dir/protocol-gate-semantic-status-violation.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-kafka-status-bad.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('"kafka_status_codes_sane": true', '"kafka_status_codes_sane": false'),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-kafka-status-bad.log" >"$tmp_dir/protocol-gate-kafka-status-bad.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject impossible Kafka semantic status codes" >&2
  exit 1
fi
grep -Fq "smoke check kafka_status_codes_sane is not true" "$tmp_dir/protocol-gate-kafka-status-bad.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-kafka-status-violation.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '"kafka_status_code_violations": []',
        '"kafka_status_code_violations": [{"semantic_status": "ERROR_26925"}]',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-kafka-status-violation.log" >"$tmp_dir/protocol-gate-kafka-status-violation.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject Kafka semantic status violations" >&2
  exit 1
fi
grep -Fq "smoke kafka_status_code_violations is not empty" "$tmp_dir/protocol-gate-kafka-status-violation.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-missing-unexpected-check.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '    "kafka_latency_ok": true,\n    "unexpected_edges": 0,\n    "unexpected_nodes": 0\n',
        '    "kafka_latency_ok": true\n',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-missing-unexpected-check.log" >"$tmp_dir/protocol-gate-missing-unexpected-check.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require unexpected topology checks" >&2
  exit 1
fi
grep -Fq "smoke check unexpected_edges is missing" "$tmp_dir/protocol-gate-missing-unexpected-check.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-no-resource-samples.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
old = '''    "after": {
      "available": true,
      "pods": {
        "nefi-agent-a": {"role": "agent", "node_name": "node-a", "cpu_millicores": 40, "memory_mib": 89},
        "nefi-server-a": {"role": "server", "cpu_millicores": 16, "memory_mib": 56}
      }
    },'''
new = '''    "after": {"available": false},'''
if old not in src:
    raise SystemExit("valid overhead resource sample block not found")
Path(sys.argv[2]).write_text(src.replace(old, new, 1), encoding="utf-8")
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-no-resource-samples.log" >"$tmp_dir/protocol-gate-no-resource-samples.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require overhead resource samples" >&2
  exit 1
fi
grep -Fq "overhead resources.after is unavailable" "$tmp_dir/protocol-gate-no-resource-samples.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-no-thresholds.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '''    "thresholds": {
      "agent_cpu_millicores": 250,
      "agent_memory_mib": 256,
      "server_cpu_millicores": 500,
      "server_memory_mib": 512
    }''',
        '''    "thresholds": {}''',
        1,
    ).replace(
        '''  "overhead": {
    "protocol": "kafka",
    "resource_thresholds": {
      "agent_cpu_millicores": 250,
      "agent_memory_mib": 256,
      "server_cpu_millicores": 500,
      "server_memory_mib": 512
    }
  }''',
        '''  "overhead": {
    "protocol": "kafka",
    "resource_thresholds": {}
  }''',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-no-thresholds.log" >"$tmp_dir/protocol-gate-no-thresholds.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require resource thresholds" >&2
  exit 1
fi
grep -Fq "overhead resources.thresholds missing required CPU/memory budget" "$tmp_dir/protocol-gate-no-thresholds.out"
grep -Fq "soak overhead.resource_thresholds missing required CPU/memory budget" "$tmp_dir/protocol-gate-no-thresholds.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-soak-missing-drop-schema.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('  "max_drop_delta": 0,\n  "overhead": {', '  "overhead": {', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-soak-missing-drop-schema.log" >"$tmp_dir/protocol-gate-soak-missing-drop-schema.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject soak summary without drop summary schema evidence" >&2
  exit 1
fi
grep -Fq "soak max_drop_delta is missing or not numeric" "$tmp_dir/protocol-gate-soak-missing-drop-schema.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-soak-missing-restart-check.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('  "restart_check": {"checked_pods": 2, "checked_containers": 2, "identity_checked": true, "failures": []},\n  "smoke": {', '  "smoke": {', 1),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-soak-missing-restart-check.log" >"$tmp_dir/protocol-gate-soak-missing-restart-check.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require soak restart check evidence" >&2
  exit 1
fi
grep -Fq "soak restart_check is missing" "$tmp_dir/protocol-gate-soak-missing-restart-check.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-soak-smoke-disabled.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace(
        '"smoke": {"enabled": true, "expectations": {"kafka": true}}',
        '"smoke": {"enabled": false, "expectations": {}}',
    ),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-soak-smoke-disabled.log" >"$tmp_dir/protocol-gate-soak-smoke-disabled.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require enabled soak smoke evidence" >&2
  exit 1
fi
grep -Fq "soak smoke.enabled is not true" "$tmp_dir/protocol-gate-soak-smoke-disabled.out"
grep -Fq "soak smoke.expectations.kafka is missing" "$tmp_dir/protocol-gate-soak-smoke-disabled.out"

sed '/\[demo\] protocol cleanup summary/,$d' "$tmp_dir/protocol-gate-valid.log" >"$tmp_dir/protocol-gate-no-cleanup.log"
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-no-cleanup.log" >"$tmp_dir/protocol-gate-no-cleanup.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require cleanup summary" >&2
  exit 1
fi
grep -Fq "missing protocol cleanup summary" "$tmp_dir/protocol-gate-no-cleanup.out"

python3 - "$tmp_dir/protocol-gate-valid.log" "$tmp_dir/protocol-gate-bpf-filter-mismatch.log" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8")
Path(sys.argv[2]).write_text(
    src.replace('"agent_bpf_protocol_filter_default": true', '"agent_bpf_protocol_filter_default": false')
    .replace('"nefi-agent-a": "HTTP,HTTP2,DNS,Redis"', '"nefi-agent-a": "HTTP,HTTP2,DNS,Redis,Kafka"'),
    encoding="utf-8",
)
PY
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-bpf-filter-mismatch.log" >"$tmp_dir/protocol-gate-bpf-filter-mismatch.out" 2>&1; then
  echo "[ci] expected protocol gate checker to reject cleanup BPF filter mismatch" >&2
  exit 1
fi
grep -Fq "cleanup agent_bpf_protocol_filter_default is not true" "$tmp_dir/protocol-gate-bpf-filter-mismatch.out"

sed '/\[soak\] summary/,$d' "$tmp_dir/protocol-gate-valid.log" >"$tmp_dir/protocol-gate-no-soak.log"
if python3 support/scripts/protocol-gate-check.py --protocol kafka --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-no-soak.log" >"$tmp_dir/protocol-gate-no-soak.out" 2>&1; then
  echo "[ci] expected protocol gate checker to require soak summary" >&2
  exit 1
fi
grep -Fq "missing soak summary" "$tmp_dir/protocol-gate-no-soak.out"

echo "[ci] protocol gate checker requires protocol-specific detail attributes across optional protocols"
python3 - "$tmp_dir" <<'PY'
import importlib.util
import json
import sys
from copy import deepcopy
from pathlib import Path

tmp_dir = Path(sys.argv[1])
sys.dont_write_bytecode = True
module_spec = importlib.util.spec_from_file_location("protocol_gate_check", "support/scripts/protocol-gate-check.py")
gate = importlib.util.module_from_spec(module_spec)
sys.modules[module_spec.name] = gate
module_spec.loader.exec_module(gate)

thresholds = {
    "agent_cpu_millicores": 250,
    "agent_memory_mib": 256,
    "server_cpu_millicores": 500,
    "server_memory_mib": 512,
}

cases = tuple(sorted(gate.PROTOCOLS))

expected_attrs = {
    "postgresql": ("operation", "command", "table", "status"),
    "mysql": ("operation", "command", "table", "status"),
    "kafka": ("api", "direction", "topic", "status"),
    "amqp": ("method", "direction", "exchange", "routing_key", "status"),
    "nats": ("command", "direction", "subject", "reply_to", "status"),
    "mongodb": ("command", "database", "collection", "status"),
    "cassandra": ("operation", "keyspace", "table", "status"),
}

base_attrs = {
    "postgresql": {"command": "QUERY", "table": "demo_items", "status": "OK"},
    "mysql": {"command": "COM_QUERY", "table": "demo_items", "status": "OK"},
    "kafka": {"direction": "producer", "topic": "nefi-demo", "status": "OK"},
    "amqp": {"direction": "producer", "exchange": "amq.topic", "routing_key": "orders", "status": "OK"},
    "nats": {"direction": "producer", "subject": "orders.lookup", "reply_to": "_INBOX.1", "status": "OK"},
    "mongodb": {"database": "nefi_demo", "collection": "demo_items", "status": "OK"},
    "cassandra": {"keyspace": "nefi_demo", "table": "demo_items", "status": "OK"},
}

def operation_for_protocol(spec, protocol):
    for required_protocol, operations in spec.required_operations:
        if required_protocol == protocol:
            return operations[0]
    raise SystemExit(f"missing required operation fixture for {protocol}")

def attributes_for(protocol, operation):
    attrs = dict(base_attrs[protocol])
    if protocol in {"postgresql", "mysql", "cassandra"}:
        attrs["operation"] = operation
    elif protocol == "kafka":
        attrs["api"] = operation
    elif protocol == "amqp":
        attrs["method"] = operation
    elif protocol in {"nats", "mongodb"}:
        attrs["command"] = operation
    if tuple(attrs.get(key, "") and key for key in expected_attrs[protocol]) != expected_attrs[protocol]:
        raise SystemExit(f"incomplete fixture attributes for {protocol}: {attrs}")
    return attrs

def protocol_log(protocol_name):
    spec = gate.PROTOCOLS[protocol_name]
    checks = {key: True for key in gate.CLEAN_CHECKS}
    checks.update({key: 0 for key in gate.ZERO_CHECKS})
    for check in spec.latency_checks:
        checks[check] = True
    smoke = {
        "checks": checks,
        "topology_window_sec": 120,
        "edge_latency_window_sec": 120,
        "event_semantic_protocol_counts": {label: 12 for label in spec.semantic_labels},
        "event_semantic_operation_counts": {
            protocol: {operation: 4 for operation in operations}
            for protocol, operations in spec.required_operations
        },
        "topology_protocol_counts": {label: 1 for label in spec.semantic_labels},
        "optional_protocol_expectations": {label: True for label in spec.smoke_expectations},
        "optional_protocol_window": {
            label: {
                "state": "expected_semantic_events",
                "semantic_event_count": 12,
                "topology_edge_count": 1,
            }
            for label in spec.semantic_labels
        },
        "missing_expected_optional_protocols": {},
        "unexpected_optional_api_events": {},
        "stale_optional_topology_edges": {},
        "semantic_status_code_violations": [],
        "observation_contract_version": 1,
        "observation_contract_violations": [],
        "observation_event_protocol_counts": {label: 8 for label in spec.semantic_labels if label in ("amqp", "nats")},
        "observation_topology_protocol_counts": {label: 1 for label in spec.semantic_labels if label in ("amqp", "nats")},
        "kafka_status_code_violations": [],
    }
    for check in spec.latency_checks:
        detail_key, protocol = gate.LATENCY_DETAIL_BY_CHECK[check]
        operation = operation_for_protocol(spec, protocol)
        smoke[detail_key] = {
            "sample_count": 2,
            "sample_limit": 1000,
            "total_latency_samples": 2,
            "samples_truncated": False,
            "matched_events": 2,
            "scanned_events": 2,
            "scan_limit": 5000,
            "scan_limited": False,
            "window_sec": 120,
            "avg_latency_ms": 1.5,
            "p50_ms": 1.0,
            "p95_ms": 2.0,
            "p99_ms": 2.5,
            "method_summary_count": 1,
            "method_summary_limit": 8,
            "method_summaries_truncated": False,
            "methods": [
                {
                    "protocol": protocol,
                    "method": operation,
                    "path": "resource:demo",
                    "attributes": attributes_for(protocol, operation),
                    "total": 2,
                    "status_counts": [{"status": 0, "count": 2}],
                }
            ],
        }
    overhead = {
        "protocol": spec.overhead_protocol,
        "duration_seconds": 60,
        "failures": [],
        "max_drop_delta": 0,
        "verdict": {
            "status": "pass",
            "primary_cause": "none",
            "causes": [],
            "reason": "No drop, reserve failure, resource budget, gRPC uprobe, or server backpressure failure was observed.",
            "action": "Continue canary or promotion validation for this protocol context.",
        },
        "agents": {
            "before_connected": 1,
            "before_total": 1,
            "before_nodes": ["node-a"],
            "after_connected": 1,
            "after_total": 1,
            "after_nodes": ["node-a"],
            "by_node": {
                "node-a": {
                    "connected": True,
                    "delta": {key: 0 for key in gate.AGENT_DELTA_KEYS},
                    "rates": {key: 0 for key in gate.AGENT_RATE_KEYS},
                }
            },
        },
        "server_delta": {"hub_client_drops": 0, "store_subscriber_drops": 0},
        "resources": {
            "after": {
                "available": True,
                "pods": {
                    "nefi-agent-a": {
                        "role": "agent",
                        "node_name": "node-a",
                        "cpu_millicores": 40,
                        "memory_mib": 89,
                    },
                    "nefi-server-a": {
                        "role": "server",
                        "cpu_millicores": 16,
                        "memory_mib": 56,
                    },
                },
            },
            "failures": [],
            "thresholds": thresholds,
        },
    }
    overhead["agents"]["by_node"]["node-a"]["delta"]["events_read"] = 100
    overhead["agents"]["by_node"]["node-a"]["delta"]["events_enqueued"] = 90
    overhead["agents"]["by_node"]["node-a"]["delta"]["events_sent"] = 90
    overhead["agents"]["by_node"]["node-a"]["delta"]["bpf_main_events_submitted"] = 100
    overhead["agents"]["by_node"]["node-a"]["rates"]["events_read_per_sec"] = 1.667
    overhead["agents"]["by_node"]["node-a"]["rates"]["events_enqueued_per_sec"] = 1.5
    overhead["agents"]["by_node"]["node-a"]["rates"]["events_sent_per_sec"] = 1.5
    overhead["agents"]["by_node"]["node-a"]["rates"]["bpf_main_events_submitted_per_sec"] = 1.667
    soak = {
        "status": "pass",
        "protocol": spec.overhead_protocol,
        "duration_seconds": 60,
        "failures": [],
        "max_drop_delta": 0,
        "overhead": {"protocol": spec.overhead_protocol, "resource_thresholds": thresholds},
        "restart_check": {"checked_pods": 2, "checked_containers": 2, "identity_checked": True, "failures": []},
        "smoke": {"enabled": True, "expectations": {key: True for key in spec.soak_expectations}},
    }
    cleanup = {
        "kind": "protocol_cleanup",
        "protocol": spec.cleanup_protocol,
        "config_key": spec.cleanup_config_key,
        "config_value": "false",
        "config_disabled": True,
        "agent_bpf_protocol_filter_checked": True,
        "agent_bpf_protocol_filter_expected": gate.DEFAULT_BPF_PROTOCOL_FILTER,
        "agent_bpf_protocol_filter_default": True,
        "agent_bpf_protocol_filters": {"nefi-agent-a": gate.DEFAULT_BPF_PROTOCOL_FILTER},
        "agent_bpf_protocol_filter_errors": [],
        "failures": [],
    }
    return [smoke, overhead, soak, cleanup]

case_lines = []
for protocol in cases:
    objects = protocol_log(protocol)
    valid_path = tmp_dir / f"protocol-gate-{protocol}-detail-attrs-valid.log"
    valid_path.write_text("\n".join(json.dumps(obj, sort_keys=True) for obj in objects), encoding="utf-8")

    for check in gate.PROTOCOLS[protocol].latency_checks:
        invalid_objects = deepcopy(objects)
        detail_key, detail_protocol = gate.LATENCY_DETAIL_BY_CHECK[check]
        missing_key = expected_attrs[detail_protocol][0]
        del invalid_objects[0][detail_key]["methods"][0]["attributes"][missing_key]
        invalid_path = tmp_dir / f"protocol-gate-{protocol}-{detail_protocol}-detail-attrs-missing.log"
        invalid_path.write_text("\n".join(json.dumps(obj, sort_keys=True) for obj in invalid_objects), encoding="utf-8")
        case_lines.append(f"{protocol} {detail_protocol} {missing_key}")
        print(f"{protocol} {detail_protocol} {missing_key}")

(tmp_dir / "protocol-gate-detail-attr-cases.txt").write_text("\n".join(case_lines) + "\n", encoding="utf-8")
PY

while read -r protocol detail_protocol missing_key; do
  test -n "$protocol" || continue
  if ! python3 support/scripts/protocol-gate-check.py --protocol "$protocol" --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-${protocol}-detail-attrs-valid.log" >"$tmp_dir/protocol-gate-${protocol}-detail-attrs-valid.out" 2>&1; then
    echo "[ci] expected protocol gate checker to accept valid ${protocol} detail attributes" >&2
    cat "$tmp_dir/protocol-gate-${protocol}-detail-attrs-valid.out" >&2
    exit 1
  fi
  if python3 support/scripts/protocol-gate-check.py --protocol "$protocol" --require-soak --require-resource-thresholds --log "$tmp_dir/protocol-gate-${protocol}-${detail_protocol}-detail-attrs-missing.log" >"$tmp_dir/protocol-gate-${protocol}-${detail_protocol}-detail-attrs-missing.out" 2>&1; then
    echo "[ci] expected protocol gate checker to reject missing ${protocol}/${detail_protocol} detail attribute ${missing_key}" >&2
    exit 1
  fi
  grep -Fq "required operation/status/attributes evidence" "$tmp_dir/protocol-gate-${protocol}-${detail_protocol}-detail-attrs-missing.out"
done <"$tmp_dir/protocol-gate-detail-attr-cases.txt"

require_text support/Makefile "protocol-gate-check:"
require_text support/Makefile "demo-protocol-validate-gated:"
require_text support/Makefile "support/scripts/protocol-gate-check.py --protocol"
require_text support/Makefile "--require-resource-thresholds"
require_text support/Makefile "LOG is required"
require_text support/Makefile "capture soak/cleanup evidence"
require_text support/Makefile "smoke/overhead/soak/resource-sample/cleanup evidence"
require_text support/scripts/protocol-gate-check.py "smoke/overhead/soak/cleanup JSON summaries"
require_text support/scripts/protocol-gate-check.py "overhead resource samples"
require_text support/scripts/protocol-gate-check.py "semantic_status_codes_consistent"
require_text support/scripts/protocol-gate-check.py "semantic_status_code_violations"
require_text support/scripts/protocol-gate-check.py "kafka_status_codes_sane"
require_text support/scripts/protocol-gate-check.py "kafka_status_code_violations"
require_text support/scripts/protocol-gate-check.py "event_semantic_operation_counts"
require_text support/scripts/protocol-gate-check.py "topology_window_sec"
require_text support/scripts/protocol-gate-check.py "edge_latency_window_sec"
require_text support/scripts/protocol-gate-check.py "window_sec"
require_text support/scripts/protocol-gate-check.py "sample_count"
require_text support/scripts/protocol-gate-check.py "sample_limit"
require_text support/scripts/protocol-gate-check.py "total_latency_samples"
require_text support/scripts/protocol-gate-check.py "samples_truncated"
require_text support/scripts/protocol-gate-check.py "matched_events"
require_text support/scripts/protocol-gate-check.py "scanned_events"
require_text support/scripts/protocol-gate-check.py "scan_limit"
require_text support/scripts/protocol-gate-check.py "scan_limited"
require_text support/scripts/protocol-gate-check.py "method_summary_count"
require_text support/scripts/protocol-gate-check.py "method_summary_limit"
require_text support/scripts/protocol-gate-check.py "method_summaries_truncated"
require_text support/scripts/protocol-gate-check.py "unexpected_edges"
require_text support/scripts/protocol-gate-check.py "unexpected_nodes"
require_text support/scripts/protocol-gate-check.py "overhead verdict.status"
require_text support/scripts/k8s-overhead-check.sh "primary_cause"
require_text support/scripts/k8s-overhead-check.sh '"reason":'
require_text support/scripts/k8s-overhead-check.sh '"action":'
require_text support/scripts/k8s-overhead-check.sh "Continue canary or promotion validation"
require_text support/scripts/k8s-smoke-test.sh "total_latency_samples"
require_text support/scripts/k8s-smoke-test.sh "method_summary_count"
require_text support/docs/user-guide.ko.md "demo-protocol-validate-gated PROTOCOL=sql"
require_text support/docs/user-guide.ko.md "cleanup summary"
require_text support/docs/user-guide.ko.md "CPU/memory threshold, overhead summary의"
require_text support/docs/user-guide.ko.md "agent/server CPU/memory resource sample이 모두 필수"
require_text support/docs/user-guide.ko.md "semantic_status_code_violations=[]"
require_text support/docs/user-guide.ko.md "stale evidence"
require_text support/docs/user-guide.ko.md "demo-latency-schema-check"
require_text support/docs/user-guide.ko.md "NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT"
require_text support/docs/troubleshooting.ko.md "demo-protocol-validate-gated PROTOCOL=mysql-live"
require_text support/docs/troubleshooting.ko.md "protocol_cleanup"
require_text support/docs/troubleshooting.ko.md "semantic_status_code_violations"
require_text support/docs/troubleshooting.ko.md "sample_count"
require_text support/docs/troubleshooting.ko.md "sample_limit"
require_text support/docs/troubleshooting.ko.md "total_latency_samples"
require_text support/docs/troubleshooting.ko.md "samples_truncated"
require_text support/docs/troubleshooting.ko.md "matched_events"
require_text support/docs/troubleshooting.ko.md "scanned_events"
require_text support/docs/troubleshooting.ko.md "scan_limit"
require_text support/docs/troubleshooting.ko.md "scan_limited"
require_text support/docs/troubleshooting.ko.md "method_summary_count"
require_text support/docs/troubleshooting.ko.md "method_summary_limit"
require_text support/docs/troubleshooting.ko.md "method_summaries_truncated"
require_text support/docs/troubleshooting.ko.md "evidence 포맷이 낡은"
require_text support/docs/troubleshooting.ko.md "demo-latency-schema-check"
require_text support/docs/protocol-expansion-roadmap.ko.md "protocol-gate-check.py"
require_text support/docs/protocol-expansion-roadmap.ko.md "NEFI_OVERHEAD_MAX_*"
require_text support/docs/protocol-expansion-roadmap.ko.md "semantic_status_code_violations=[]"
require_text support/docs/protocol-expansion-roadmap.ko.md "kafka_status_code_violations=[]"
require_text support/docs/protocol-expansion-roadmap.ko.md "stale evidence"
require_text support/docs/protocol-expansion-roadmap.ko.md "agent_bpf_protocol_filter_default=true"
require_text support/docs/protocol-expansion-roadmap.ko.md "demo-latency-schema-check"

echo "[ci] k8s check scripts PASS"
