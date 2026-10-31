#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/nefi-security-privacy.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
mkdir -p "$tmp_dir/gotmp" "$tmp_dir/gocache"
export GOTMPDIR="${GOTMPDIR:-$tmp_dir/gotmp}"
export GOCACHE="${GOCACHE:-$tmp_dir/gocache}"
GO_TEST_PARALLELISM="${GO_TEST_PARALLELISM:-2}"

require_text() {
  local file="$1"
  local expected="$2"

  if ! grep -Fq -- "$expected" "$file"; then
    echo "[ci] expected ${file} to contain: ${expected}" >&2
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

echo "[ci] README describes the metadata-only transport boundary"
require_text README.md "Raw payload bytes never cross the agent/server boundary"
require_text README.md "NEFI_UNSAFE_ALLOW_LOG_PAYLOAD=1"
require_text README.md "TLS uprobes are explicit canary/debug opt-ins"
require_text README.ko.md "raw payload bytes는 agent/server 경계를 통과하지"
require_text README.ko.md "NEFI_UNSAFE_ALLOW_LOG_PAYLOAD=1"
require_text README.ko.md "TLS uprobe는 명시적인 canary/debug opt-in"
reject_text README.md "NEFI_UNSAFE_ALLOW_SEND_PAYLOAD"
reject_text README.ko.md "NEFI_UNSAFE_ALLOW_SEND_PAYLOAD"
reject_text README.md "including TLS-encrypted payloads"
reject_text README.ko.md "TLS 암호화 트래픽을 포함"

echo "[ci] security/privacy tests cover payload-free API and WebSocket output"
require_text source/internal/server/api/handler_test.go "TestGetEventsDoesNotExposePayload"
require_text source/internal/server/api/handler_test.go "TestGetEventsFiltersExpandedSemanticAttributes"
require_text source/internal/server/hub/hub_test.go "TestMarshalEventDoesNotExposePayload"
require_text source/internal/server/hub/hub_test.go "TestMarshalEventFiltersExpandedSemanticAttributes"
require_text source/internal/agent/grpc/sender_test.go "TestSenderSendsMetadataWithoutPayloadByDefault"
require_text source/internal/agent/grpc/sender_test.go "TestSenderNeverForwardsCapturedPayload"
require_text source/internal/agent/grpc/sender_test.go "TestSenderSendsExpandedSemanticMetadataWithoutPayload"
require_text source/internal/server/collector/collector_test.go "TestProcessTraceEventIgnoresLegacyPayload"
require_text source/internal/server/collector/collector_test.go "TestProcessTraceEventStoresOnlySanitizedMetadata"
require_text source/internal/model/protocol_test.go "TestFilterSemanticProtocolAttributes"
require_text source/internal/model/protocol_test.go "TestFilterHTTPPath"
require_text source/internal/model/protocol_test.go "TestFilterGRPCPath"
require_text source/internal/agent/grpc/sender.go "FilterSemanticProtocolAttributes"
require_text source/internal/agent/grpc/sender.go "FilterHTTPPath"
require_text source/internal/agent/grpc/sender.go "FilterGRPCPath"
reject_text source/internal/agent/grpc/sender.go "proto.Payload"
reject_text source/internal/agent/grpc/sender.go "SendPayload"
reject_text source/cmd/nefi-agent/main.go "send-payload"
reject_text source/cmd/nefi-agent/main.go "unsafeSendPayloadEnv"
require_text source/cmd/nefi-agent/main.go "unsafeLogPayloadEnv"
require_text source/cmd/nefi-agent/config_test.go "TestValidateAgentConfigRejectsLogPayloadWithoutUnsafeEnv"
require_text source/cmd/nefi-agent/config_test.go "TestValidateAgentConfigAllowsLogPayloadWithUnsafeEnv"
require_text source/internal/server/collector/collector.go "FilterSemanticProtocolAttributes"
require_text source/internal/server/collector/collector.go "FilterHTTPPath"
require_text source/internal/server/collector/collector.go "FilterGRPCPath"
require_text source/internal/server/collector/collector.go "event.Payload = nil"
reject_text source/internal/server/collector/collector.go "source/internal/semantic/"
reject_text source/internal/server/collector/collector.go "enrichHTTP"
reject_text source/internal/server/collector/collector.go "enrichGRPCHeader"
require_text source/internal/server/api/handler.go "FilterSemanticProtocolAttributes"
require_text source/internal/server/api/handler.go "FilterHTTPPath"
require_text source/internal/server/api/handler.go "FilterGRPCPath"
require_text source/internal/server/hub/hub.go "FilterSemanticProtocolAttributes"
require_text source/internal/server/hub/hub.go "FilterHTTPPath"
require_text source/internal/server/hub/hub.go "FilterGRPCPath"

echo "[ci] security/privacy tests cover semantic operation/resource/status caps"
require_text source/internal/model/protocol.go "SemanticFieldValueLimit"
require_text source/internal/model/protocol_test.go "TestFilterSemanticFieldValue"
require_text source/internal/agent/grpc/sender.go "FilterSemanticFieldValue"
require_text source/internal/server/collector/collector.go "FilterSemanticFieldValue"
require_text source/internal/server/aggregator/aggregator.go "FilterSemanticFieldValue"
require_text source/internal/server/api/handler.go "FilterSemanticFieldValue"
require_text source/internal/server/hub/hub.go "FilterSemanticFieldValue"
require_text support/scripts/k8s-smoke-test.sh "MAX_SEMANTIC_FIELD_VALUE_LEN"
require_text support/docs/security-privacy.ko.md "semantic_operation"
require_text support/docs/security-privacy.ko.md "최대 256바이트 + \`...\` suffix"

echo "[ci] security/privacy tests cover topology operation/resource key caps"
require_text source/internal/model/protocol.go "SemanticOperationResourceKeyLimit"
require_text source/internal/model/protocol_test.go "TestSemanticProtocolOperationResourceKeyLimit"
require_text source/internal/server/aggregator/aggregator.go "SemanticOperationResourceKeyLimit"
require_text support/scripts/ci/test-protocol-registry-drift.sh "operation_resource_key_limit"
require_text source/ui/src/lib/protocols.js "SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT"
require_text support/docs/security-privacy.ko.md "edge별 64개 (\`model.SemanticOperationResourceKeyLimit\`)"

echo "[ci] security/privacy tests cover protocol redaction policies"
require_text source/internal/model/protocol.go "ProtocolRedactionPathOnly"
require_text source/internal/model/protocol.go "ProtocolRedactionMetadataOnly"
require_text source/internal/model/protocol_test.go "TestSemanticProtocolParserAndRedactionPolicy"
require_text support/docs/security-privacy.ko.md "redaction policy"
require_text support/docs/security-privacy.ko.md "NEFI_UNSAFE_ALLOW_LOG_PAYLOAD=1"
require_text support/docs/security-privacy.ko.md 'legacy `Payload` wire field'
require_text support/docs/security-privacy.ko.md "TLS uprobe가 캡처한 복호화 평문"
require_text support/docs/protocol-expansion-roadmap.ko.md "Parser package와 redaction policy"
require_text support/docs/security-privacy.ko.md "Dashboard protocol filter는 endpoint metric 행만 좁히며 protocol-specific attributes나 raw payload를 새로 표시하지 않는다."

echo "[ci] security/privacy tests cover /api/v1/agents diagnostic redaction"
require_text source/internal/server/api/handler.go "redactDiagnosticString"
require_text source/internal/server/api/handler.go "[redacted-proc-path]"
require_text source/internal/server/api/handler_test.go "TestGetAgentsRedactsProcPathsFromTelemetryDiagnostics"
require_text support/docs/security-privacy.ko.md "[redacted-proc-path]"

echo "[ci] deploy verifier enforces privacy-safe manifest defaults"
require_text support/scripts/ci/verify-deploy.sh 'reject_text "$file" '\''--send-payload'\'''
require_text support/scripts/ci/verify-deploy.sh 'require_text "$file" '\''--log-payload=false'\'''
require_text support/scripts/ci/verify-deploy.sh 'require_text "$file" '\''--enable-openssl-uprobe=false'\'''
require_text support/scripts/ci/verify-deploy.sh 'require_text "$file" '\''--tls-uprobe-targets='\'''
require_text support/scripts/ci/verify-deploy.sh 'require_text "$file" '\''--dangerously-enable-gotls-uprobe=false'\'''
require_text support/scripts/ci/verify-deploy.sh "websocket_max_clients"
require_text support/scripts/ci/verify-deploy.sh "require_nonnegative_int"
require_text support/scripts/ci/test-deploy-verifier.sh "server-websocket-negative"
require_text support/deploy/base/server-deployment.yaml "--websocket-max-clients=\$(NEFI_WEBSOCKET_MAX_CLIENTS)"
require_text support/docs/security-privacy.ko.md "--websocket-max-clients"
require_text support/scripts/ci/verify-deploy.sh "require_collector_service_split"
require_text support/scripts/ci/verify-deploy.sh "nefi-collector.nefi.svc.cluster.local:9090"
require_text support/scripts/ci/test-deploy-verifier.sh "deploy verifier rejects raw payload forwarding"
require_text support/scripts/ci/test-deploy-verifier.sh "deploy verifier rejects enabled OpenSSL uprobe"
require_text support/scripts/ci/test-deploy-verifier.sh "deploy verifier rejects missing collector service split"
require_text support/docs/security-privacy.ko.md "nefi-collector"
require_text support/docs/security-privacy.ko.md "collector-write-path-security.ko.md"
require_text support/docs/collector-write-path-security.ko.md "TokenReview"
require_text support/docs/collector-write-path-security.ko.md "mTLS"
require_text support/docs/collector-write-path-security.ko.md "fake event"
require_text README.md "collector-write-path-security.ko.md"
require_text README.ko.md "collector-write-path-security.ko.md"

echo "[ci] smoke test covers payload exposure checks"
require_text support/scripts/k8s-smoke-test.sh "events_payload_clean"
require_text support/scripts/k8s-smoke-test.sh "events_semantic_attributes_clean"
require_text support/scripts/k8s-smoke-test.sh "events_path_fields_clean"
require_text support/scripts/k8s-smoke-test.sh "path_fields_clean"
require_text support/scripts/k8s-smoke-test.sh "websocket_payload_clean"
require_text support/scripts/k8s-smoke-test.sh "payload-free, path-only, semantic status-code consistent, Kafka status-code sane, and allowlisted events/websocket messages"
require_text support/scripts/k8s-smoke-test.sh "websocket event exposed unfiltered HTTP/gRPC path"

echo "[ci] security/privacy Go regression tests"
go test \
  -p="$GO_TEST_PARALLELISM" \
  ./source/internal/agent/grpc \
  ./source/internal/server/collector \
  ./source/internal/server/api \
  ./source/internal/server/hub

echo "[ci] security/privacy PASS"
