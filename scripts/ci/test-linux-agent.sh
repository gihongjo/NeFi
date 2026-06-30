#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

EBPF_GENERATE_IMAGE="${EBPF_GENERATE_IMAGE:-nefi-ebpf-generate:local}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"
GO_TEST_PARALLELISM="${GO_TEST_PARALLELISM:-2}"

echo "[ci] building Linux eBPF/Go toolchain image: ${EBPF_GENERATE_IMAGE}"
docker build --target agent-build-base -f Dockerfile.agent -t "$EBPF_GENERATE_IMAGE" .

echo "[ci] linux/amd64 agent and server package tests"
docker run --rm \
  -v "$ROOT_DIR:/app" \
  -v "$tmp_dir:/ci-cache" \
  -e GOTMPDIR=/ci-cache/gotmp \
  -e GOCACHE=/ci-cache/gocache \
  -w /app \
  "$EBPF_GENERATE_IMAGE" \
  go test \
    -p="$GO_TEST_PARALLELISM" \
    ./cmd/nefi-agent \
    ./internal/agent/ebpf \
    ./internal/agent/grpc \
    ./internal/agent/k8s \
    ./internal/model \
    ./internal/server/aggregator \
    ./internal/server/app \
    ./internal/server/connstore \
    ./internal/server/collector \
    ./internal/server/api \
    ./internal/server/k8s \
    ./internal/semantic/amqpparse \
    ./internal/semantic/cqlparse \
    ./internal/semantic/dnsparse \
    ./internal/semantic/grpcparse \
    ./internal/semantic/http2parse \
    ./internal/semantic/httpparse \
    ./internal/semantic/kafkaparse \
    ./internal/semantic/mongoparse \
    ./internal/semantic/mysqlparse \
    ./internal/semantic/natsparse \
    ./internal/semantic/pgsqlparse \
    ./internal/semantic/redisparse \
    ./internal/semantic/sqlparse \
    ./internal/workload
