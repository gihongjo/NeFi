#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

EBPF_GENERATE_IMAGE="${EBPF_GENERATE_IMAGE:-nefi-ebpf-generate:local}"
NEFI_LINUX_AGENT_SKIP_IMAGE_BUILD="${NEFI_LINUX_AGENT_SKIP_IMAGE_BUILD:-0}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"
GO_TEST_PARALLELISM="${GO_TEST_PARALLELISM:-2}"

echo "[ci] linux agent semantic status/code coverage guards"
python3 - <<'PY'
from pathlib import Path

text = Path("source/cmd/nefi-agent/semantic_enricher_test.go").read_text(encoding="utf-8")
required = {
    "dns": (
        "TestSemanticEnricherDNSResponseErrorWithoutCache",
        'respMD.SemanticStatus != "NXDOMAIN"',
        "respMD.SemanticStatusCode != 3",
    ),
    "redis": (
        "TestSemanticEnricherRedisErrorResponse",
        'respMD.SemanticStatus != "WRONGTYPE"',
        "respMD.SemanticStatusCode != 1",
    ),
    "postgresql": (
        "TestSemanticEnricherPostgreSQLErrorResponse",
        'respMD.SemanticStatus != "23505"',
        "respMD.SemanticStatusCode != 1",
    ),
    "mysql": (
        "TestSemanticEnricherMySQLErrorResponse",
        'respMD.SemanticStatus != "23000"',
        "respMD.SemanticStatusCode != 1122",
    ),
    "kafka": (
        "TestSemanticEnricherKafkaErrorResponse",
        'respMD.SemanticStatus != "ERROR_3"',
        "respMD.SemanticStatusCode != 3",
    ),
    "amqp-return": (
        "TestSemanticEnricherAMQPReturnError",
        'md.SemanticStatus != "RETURN_312"',
        "md.SemanticStatusCode != 312",
    ),
    "amqp-nack": (
        "TestSemanticEnricherAMQPConfirmNackAndMultipleAck",
        'respMD.SemanticStatus != "NACK"',
        "respMD.SemanticStatusCode != 1",
    ),
    "nats": (
        "TestSemanticEnricherNATSPublishAndError",
        'errMD.SemanticStatus != "ERROR"',
        "errMD.SemanticStatusCode != 1",
    ),
    "mongodb": (
        "TestSemanticEnricherMongoErrorResponse",
        'respMD.SemanticStatus != "ERROR"',
        "respMD.SemanticStatusCode != 13",
    ),
    "cassandra": (
        "TestSemanticEnricherCQLErrorResponse",
        'respMD.SemanticStatus != "ERROR_4096"',
        "respMD.SemanticStatusCode != 4096",
    ),
}

missing = []
for protocol, markers in required.items():
    for marker in markers:
        if marker not in text:
            missing.append(f"{protocol}: missing {marker!r}")

if missing:
    raise SystemExit(
        "source/cmd/nefi-agent semantic enricher tests must keep error status/status_code coverage:\n"
        + "\n".join(missing)
    )
PY

if [ "$NEFI_LINUX_AGENT_SKIP_IMAGE_BUILD" = "1" ]; then
  echo "[ci] using existing Linux eBPF/Go toolchain image: ${EBPF_GENERATE_IMAGE}"
  if ! docker image inspect "$EBPF_GENERATE_IMAGE" >/dev/null 2>&1; then
    echo "[ci] ${EBPF_GENERATE_IMAGE} does not exist; unset NEFI_LINUX_AGENT_SKIP_IMAGE_BUILD or build it first" >&2
    exit 1
  fi
else
  echo "[ci] building Linux eBPF/Go toolchain image: ${EBPF_GENERATE_IMAGE}"
  docker build --target agent-build-base -f support/Dockerfile.agent -t "$EBPF_GENERATE_IMAGE" .
fi

echo "[ci] Linux agent and server package tests (toolchain image architecture)"
docker run --rm \
  -v "$ROOT_DIR:/app" \
  -v "$tmp_dir:/ci-cache" \
  -e GOTMPDIR=/ci-cache/gotmp \
  -e TMPDIR=/ci-cache/gotmp \
  -e GOCACHE=/ci-cache/gocache \
  -w /app \
  "$EBPF_GENERATE_IMAGE" \
  go test \
    -p="$GO_TEST_PARALLELISM" \
    ./source/cmd/nefi-agent \
    ./source/internal/agent/ebpf \
    ./source/internal/agent/grpc \
    ./source/internal/agent/k8s \
    ./source/internal/model \
    ./source/internal/server/aggregator \
    ./source/internal/server/app \
    ./source/internal/server/connstore \
    ./source/internal/server/collector \
    ./source/internal/server/api \
    ./source/internal/server/k8s \
    ./source/internal/semantic/amqpparse \
    ./source/internal/semantic/cqlparse \
    ./source/internal/semantic/dnsparse \
    ./source/internal/semantic/grpcparse \
    ./source/internal/semantic/http2parse \
    ./source/internal/semantic/httpparse \
    ./source/internal/semantic/kafkaparse \
    ./source/internal/semantic/mongoparse \
    ./source/internal/semantic/mysqlparse \
    ./source/internal/semantic/natsparse \
    ./source/internal/semantic/pgsqlparse \
    ./source/internal/semantic/redisparse \
    ./source/internal/semantic/sqlparse \
    ./source/internal/workload
