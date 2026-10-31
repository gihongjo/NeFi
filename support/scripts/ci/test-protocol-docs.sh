#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

python3 - <<'PY'
from __future__ import annotations

import sys
from pathlib import Path

FILES = {
    "makefile": Path("support/Makefile"),
    "roadmap": Path("support/docs/protocol-expansion-roadmap.ko.md"),
    "matrix": Path("support/docs/topology-edge-matrix.ko.md"),
    "user_guide": Path("support/docs/user-guide.ko.md"),
    "troubleshooting": Path("support/docs/troubleshooting.ko.md"),
    "configuration": Path("support/docs/configuration.ko.md"),
    "architecture": Path("support/docs/architecture-runtime.ko.md"),
}

texts = {name: path.read_text(encoding="utf-8") for name, path in FILES.items()}

protocols = [
    {
        "gate": "sql",
        "demo": "sql",
        "flag": "enable_sql_semantic",
        "semantic": ["postgresql", "mysql"],
        "manifest": "support/deploy/demo-sql-workloads.yaml",
    },
    {
        "gate": "mysql-live",
        "demo": "mysql-live",
        "flag": "enable_sql_semantic",
        "semantic": ["mysql"],
        "manifest": "support/deploy/demo-mysql-live-workloads.yaml",
    },
    {
        "gate": "kafka",
        "demo": "kafka",
        "flag": "enable_kafka_semantic",
        "semantic": ["kafka"],
        "manifest": "support/deploy/demo-kafka-workloads.yaml",
    },
    {
        "gate": "kafka-live",
        "demo": "kafka-live",
        "flag": "enable_kafka_semantic",
        "semantic": ["kafka"],
        "manifest": "support/deploy/demo-kafka-live-workloads.yaml",
    },
    {
        "gate": "amqp",
        "demo": "amqp",
        "flag": "enable_amqp_semantic",
        "semantic": ["amqp"],
        "manifest": "support/deploy/demo-amqp-workloads.yaml",
    },
    {
        "gate": "nats",
        "demo": "nats",
        "flag": "enable_nats_semantic",
        "semantic": ["nats"],
        "manifest": "support/deploy/demo-nats-workloads.yaml",
    },
    {
        "gate": "mongo",
        "demo": "mongo",
        "flag": "enable_mongo_semantic",
        "semantic": ["mongodb"],
        "manifest": "support/deploy/demo-mongo-workloads.yaml",
    },
    {
        "gate": "cassandra",
        "demo": "cassandra",
        "flag": "enable_cassandra_semantic",
        "semantic": ["cassandra"],
        "manifest": "support/deploy/demo-cassandra-workloads.yaml",
    },
    {
        "gate": "cassandra-live",
        "demo": "cassandra-live",
        "flag": "enable_cassandra_semantic",
        "semantic": ["cassandra"],
        "manifest": "support/deploy/demo-cassandra-live-workloads.yaml",
    },
]

current_evidence = [
    (
        "roadmap",
        "/tmp/nefi-sql-operation-attr-gated-20260715.log",
        "current SQL operation/command/table/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-mysql-live-operation-attr-gated-20260715.log",
        "current MySQL live operation/command/table/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-kafka-operation-attr-gated-20260715.log",
        "current Kafka api/direction/topic/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-kafka-live-operation-attr-gated-20260715.log",
        "current Kafka live api/direction/topic/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-amqp-operation-attr-gated-20260715.log",
        "current AMQP method/direction/exchange/routing_key/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-nats-operation-attr-gated-20260715.log",
        "current NATS command/direction/subject/reply_to/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-mongo-command-attr-gated-20260715.log",
        "current MongoDB command/database/collection/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-cassandra-operation-attr-gated-20260715.log",
        "current Cassandra CQL operation/keyspace/table/status evidence",
    ),
    (
        "roadmap",
        "/tmp/nefi-cassandra-live-operation-attr-gated-20260715.log",
        "current Cassandra live operation/keyspace/table/status evidence",
    ),
]

errors: list[str] = []


def require(file_key: str, needle: str, context: str) -> None:
    if needle not in texts[file_key]:
        errors.append(f"{FILES[file_key]} missing {context}: {needle}")


for spec in protocols:
    gate = spec["gate"]
    demo = spec["demo"]
    flag = spec["flag"]

    require("makefile", f"demo-{demo}-up:", f"{gate} demo up target")
    require("makefile", f"demo-{demo}-test:", f"{gate} demo test target")
    require("makefile", f"demo-{demo}-overhead:", f"{gate} demo overhead target")
    require("makefile", f"demo-{demo}-soak:", f"{gate} demo soak target")
    require("makefile", f"demo-{demo}-down:", f"{gate} demo down target")
    require("makefile", spec["manifest"], f"{gate} manifest reference")

    for doc in ("roadmap", "matrix", "user_guide", "troubleshooting"):
        require(doc, f"PROTOCOL={gate}", f"{gate} gated validation label")

    for doc in ("matrix", "user_guide", "troubleshooting"):
        require(doc, f"make demo-{demo}-up", f"{gate} demo up doc")
        require(doc, f"make demo-{demo}-test", f"{gate} demo test doc")

    for doc in ("user_guide", "troubleshooting"):
        require(doc, f"make demo-{demo}-overhead", f"{gate} demo overhead doc")
        require(doc, f"make demo-{demo}-soak", f"{gate} demo soak doc")

    for doc in ("troubleshooting",):
        require(doc, f"make demo-{demo}-down", f"{gate} demo down doc")

    require("user_guide", f"make demo-protocol-validate-gated PROTOCOL={gate}", f"{gate} user guide gated command")
    require("troubleshooting", f"make demo-protocol-validate-gated PROTOCOL={gate}", f"{gate} troubleshooting gated command")
    require("configuration", flag, f"{gate} configuration flag")

    for semantic in spec["semantic"]:
        require("roadmap", semantic, f"{gate} roadmap semantic label {semantic}")
        require("matrix", semantic, f"{gate} matrix semantic label {semantic}")

for doc in ("roadmap", "user_guide", "troubleshooting"):
    require(doc, "semantic_status_code_violations=[]", "status/code evidence requirement")
    require(doc, "kafka_status_code_violations=[]", "Kafka status evidence requirement")
    require(doc, "agent_bpf_protocol_filter_default=true", "cleanup BPF filter evidence requirement")
    require(doc, "demo-latency-schema-check", "live latency schema preflight command")
    require(doc, "live server latency schema preflight", "live latency schema preflight policy")
    require(doc, "sample_count", "edge latency sample count evidence requirement")
    require(doc, "sample_limit", "edge latency sample limit evidence requirement")
    require(doc, "total_latency_samples", "edge latency total sample evidence requirement")
    require(doc, "samples_truncated", "edge latency sample truncation evidence requirement")
    require(doc, "topology_window_sec", "topology smoke window evidence requirement")
    require(doc, "edge_latency_window_sec", "edge latency smoke window evidence requirement")
    require(doc, "window_sec", "latency detail window evidence requirement")
    require(doc, "matched_events", "edge latency matched event evidence requirement")
    require(doc, "scanned_events", "edge latency scanned event evidence requirement")
    require(doc, "scan_limit", "edge latency scan limit evidence requirement")
    require(doc, "scan_limited", "edge latency scan limited evidence requirement")
    require(doc, "avg_latency_ms", "edge latency average evidence requirement")
    require(doc, "p50_ms", "edge latency P50 evidence requirement")
    require(doc, "p95_ms", "edge latency P95 evidence requirement")
    require(doc, "p99_ms", "edge latency P99 evidence requirement")
    require(doc, "p50_ms <= p95_ms <= p99_ms", "edge latency percentile order requirement")
    require(doc, "sample_count <= total_latency_samples <= matched_events <= scanned_events <= scan_limit", "edge latency count order requirement")
    require(doc, "sample_count < total_latency_samples", "edge latency sample truncation relationship")
    require(doc, "method_summary_count > method_summary_limit", "edge latency method summary truncation relationship")
    require(doc, "method_summary_count", "edge latency method summary count evidence requirement")
    require(doc, "method_summary_limit", "edge latency method summary limit evidence requirement")
    require(doc, "method_summaries_truncated", "edge latency method summary truncation evidence requirement")
    require(doc, "status_counts", "latency detail status distribution requirement")
    require(doc, "attributes", "latency detail attribute evidence requirement")
    require(doc, "event_semantic_operation_counts", "semantic operation count evidence requirement")
    require(doc, "duration_seconds", "soak duration evidence requirement")
    require(doc, "smoke.enabled=true", "soak smoke enabled evidence requirement")
    require(doc, "events_read", "overhead positive read evidence requirement")
    require(doc, "events_enqueued", "overhead positive enqueue evidence requirement")
    require(doc, "events_sent", "overhead positive send evidence requirement")
    require(doc, "events_filtered", "overhead telemetry evidence requirement")
    require(doc, "bpf_main_events_submitted", "BPF submitted telemetry evidence requirement")
    require(doc, "max_drop_delta", "overhead max drop evidence requirement")
    require(doc, "hub_client_drops", "server hub drop evidence requirement")
    require(doc, "store_subscriber_drops", "server store drop evidence requirement")
    require(doc, "양수", "overhead positive traffic evidence requirement")
    require(doc, "verdict.status=pass", "overhead verdict pass evidence requirement")
    require(doc, "primary_cause", "overhead primary cause evidence requirement")
    require(doc, "action", "overhead action hint evidence requirement")
    require(doc, "protocol-overhead-compare", "base/canary overhead comparison command")
    require(doc, "protocol=base", "base overhead comparison protocol requirement")

for doc, needle, context in current_evidence:
    require(doc, needle, context)

require("matrix", "status_counts", "edge latency status distribution field")
require("matrix", "attributes", "edge latency attribute field")
require("makefile", "demo-latency-schema-check:", "latency schema preflight make target")
require("makefile", "NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT", "latency schema preflight make variable")
require("makefile", "ci-protocol-gate-check:", "protocol gate checker CI target")
require("makefile", "support/scripts/ci/test-protocol-gate-check.sh", "protocol gate checker CI wrapper")
require("makefile", "ci-k8s-check-scripts:", "Kubernetes helper CI target")
require("makefile", "demo-ipv6-loopback-test:", "native IPv6 loopback gate target")
require("roadmap", "make ci-protocol-gate-check", "protocol gate checker roadmap command")
require("roadmap", "make ci-k8s-check-scripts", "Kubernetes helper roadmap command")
for doc in ("roadmap", "matrix", "user_guide"):
    require(doc, "make demo-ipv6-loopback-test", "native IPv6 loopback gate command")
require("roadmap", "bc3d072", "dual-stack live canary evidence")
require("roadmap", "remote_addr=::1", "native IPv6 event evidence")
require("matrix", "TM-HTTP-IPV6-LOOPBACK", "native IPv6 topology matrix row")
require("architecture", "4160 bytes packed layout", "dual-stack BPF event ABI")
require("architecture", "remote_addr", "canonical dual-stack endpoint field")
require("roadmap", "gate checker required attribute drift", "gate required attribute drift coverage")
require("roadmap", "p50_ms", "edge latency P50 field")
require("matrix", "p50_ms", "edge latency P50 field")
require("user_guide", "NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT", "latency schema preflight escape hatch")
for doc in ("roadmap", "matrix", "user_guide", "configuration", "architecture"):
    require(doc, "SSL_set0_rbio", "OpenSSL custom BIO support boundary")
    require(doc, "SSL_set0_wbio", "OpenSSL custom BIO support boundary")
for doc in ("roadmap", "user_guide", "configuration"):
    require(doc, "demo-openssl-http-validate", "OpenSSL gated canary command")
    require(doc, "demo-openssl-h2-grpc-validate", "OpenSSL HTTP/2 gRPC gated canary command")
    require(doc, "demo-openssl-custom-bio-validate", "OpenSSL custom BIO gated canary command")
    require(doc, "demo-openssl-h2-grpc-custom-bio-validate", "OpenSSL custom BIO HTTP/2 gRPC gated canary command")
    require(doc, "demo-openssl-redis-validate", "OpenSSL Redis gated canary command")
    require(doc, "demo-openssl-postgres-validate", "OpenSSL PostgreSQL gated canary command")
    require(doc, "SERVER_IMAGE", "matching OpenSSL server image requirement")
require("roadmap", "openssl-20260716-d3b6dc6", "historical SSL_set_fd live canary evidence")
require("roadmap", "openssl-bio-20260716-f3bef7d", "current custom BIO live canary evidence")
require("roadmap", "openssl-h2-20260716-3ab5814", "current OpenSSL HTTP/2 gRPC live canary evidence")
require("roadmap", "openssl-h2-bio-fork-20260716-337e7d7", "current custom BIO HTTP/2 gRPC live canary evidence")
require("roadmap", "openssl-redis-20260716-b6233e9", "current OpenSSL Redis live canary evidence")
require("roadmap", "openssl-postgres-20260716-ae4572d", "current OpenSSL PostgreSQL live canary evidence")
require("roadmap", "13.5/s", "current custom BIO HTTP/2 gRPC event-rate evidence")
require("roadmap", "remote_port=8443", "custom BIO remote endpoint evidence")
require("roadmap", "CONTINUATION", "OpenSSL HTTP/2 frame support boundary")
require("matrix", "TM-GRPC-OPENSSL", "OpenSSL HTTP/2 gRPC topology matrix row")
require("matrix", "TM-POSTGRES-OPENSSL", "OpenSSL PostgreSQL topology matrix row")
require("matrix", "IPv4 client path", "custom BIO topology support boundary")
require("architecture", "allowed_cgroups", "TLS cgroup allowlist architecture")
require("architecture", "sched_process_fork", "TLS fork allowlist inheritance architecture")
require("architecture", "16KiB", "bounded OpenSSL HTTP/2 reassembly architecture")
require("architecture", "dual-stack `connect`", "custom BIO client endpoint cache boundary")
for doc in ("user_guide", "troubleshooting"):
    require(doc, "NEFI_OVERHEAD_RESOURCE_WAIT_SECONDS", "metrics-server resource wait guidance")
    require(doc, "NEFI_OVERHEAD_RESOURCE_SAMPLE_INTERVAL_SECONDS", "resource sample interval guidance")
    require(doc, "cpu_millicores_max", "peak CPU budget evidence")
    require(doc, "memory_mib_max", "peak memory budget evidence")

require("matrix", "2026-07-15 기준 SQL, MySQL live, Kafka, Kafka live, AMQP, NATS, MongoDB,", "optional protocol evidence status")
require("matrix", "Cassandra CQL, Cassandra live가 현재 attribute evidence gate를 통과했다", "Cassandra optional evidence status")
require("configuration", "운영 기본값은 모두 `false`", "default-off protocol policy")
require("configuration", "Dashboard/Topology/Latency UI에서 같은 registry label과 protocol filter가 적용된다", "UI protocol filter consistency policy")
require("configuration", "TCP-only connection hint는 빈 결과가 될 수 있다", "Dashboard TCP-only endpoint metric distinction")
require("user_guide", "protocol allowlist 밖의 raw성 key", "unsafe latency detail attribute policy")
require("user_guide", "metadata-only 정책 위반", "metadata-only promotion policy")
require("troubleshooting", "protocol allowlist 밖의 raw성 key", "unsafe latency detail attribute gate troubleshooting")
require("troubleshooting", "metadata-only allowlist를 우회", "metadata-only allowlist troubleshooting")
require("troubleshooting", "field-level", "protocol gate field-level failure troubleshooting")
require("troubleshooting", "total_latency_samples=3 exceeds matched_events=2", "protocol gate count failure example")

if errors:
    for error in errors:
        print(f"[ci] protocol-docs: {error}", file=sys.stderr)
    sys.exit(1)

print(f"[ci] protocol docs PASS: {len(protocols)} optional protocol gates")
PY
