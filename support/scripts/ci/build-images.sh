#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

TARGETARCH="${TARGETARCH:-amd64}"
AGENT_CI_IMAGE="${AGENT_CI_IMAGE:-nefi-agent:ci}"
SERVER_CI_IMAGE="${SERVER_CI_IMAGE:-nefi-server:ci}"

echo "[ci] building agent image for linux/${TARGETARCH}: ${AGENT_CI_IMAGE}"
docker buildx build \
  --platform "linux/${TARGETARCH}" \
  -f support/Dockerfile.agent \
  -t "$AGENT_CI_IMAGE" \
  --load \
  .

echo "[ci] building server image for linux/${TARGETARCH}: ${SERVER_CI_IMAGE}"
docker buildx build \
  --platform "linux/${TARGETARCH}" \
  -f support/Dockerfile.server \
  -t "$SERVER_CI_IMAGE" \
  --load \
  .
