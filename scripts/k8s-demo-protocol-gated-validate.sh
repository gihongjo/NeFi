#!/usr/bin/env bash
set -euo pipefail

MAKE_BIN="${MAKE_BIN:-make}"
KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
RUN_SOAK="${RUN_SOAK:-1}"
PROTOCOL="${PROTOCOL:-${1:-}}"
LOG="${LOG:-${NEFI_PROTOCOL_GATE_LOG:-}}"

usage() {
  echo "usage: PROTOCOL=sql|mysql-live|kafka|amqp|nats|mongo|cassandra|cassandra-live RUN_SOAK=1 LOG=/tmp/nefi-protocol.log $0" >&2
  echo "       $0 sql|mysql-live|kafka|amqp|nats|mongo|cassandra|cassandra-live" >&2
}

safe_protocol_label() {
  local value="$1"
  if [[ ! "$value" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    echo "PROTOCOL must be a safe label matching [A-Za-z0-9_.-]+, got: ${value}" >&2
    exit 2
  fi
}

if [ -z "$PROTOCOL" ]; then
  usage
  exit 2
fi
safe_protocol_label "$PROTOCOL"

if [ -z "$LOG" ]; then
  LOG="${TMPDIR:-/tmp}/nefi-${PROTOCOL}-validate-$(date +%Y%m%d%H%M%S).log"
fi

mkdir -p "$(dirname "$LOG")"

echo "[demo] gated validation protocol=${PROTOCOL} run_soak=${RUN_SOAK}"
echo "[demo] capturing validation evidence to ${LOG}"

set +e
"$MAKE_BIN" demo-protocol-validate \
  KUBECTL="$KUBECTL" \
  KUBE_NAMESPACE="$NEFI_NAMESPACE" \
  DEMO_NAMESPACE="$DEMO_NAMESPACE" \
  PROTOCOL="$PROTOCOL" \
  RUN_SOAK="$RUN_SOAK" 2>&1 | tee "$LOG"
validate_rc="${PIPESTATUS[0]}"
set -e

if (( validate_rc != 0 )); then
  echo "[demo] gated validation failed before gate check; log=${LOG}" >&2
  exit "$validate_rc"
fi

"$MAKE_BIN" protocol-gate-check PROTOCOL="$PROTOCOL" LOG="$LOG"

echo "[demo] gated validation PASS protocol=${PROTOCOL} log=${LOG}"
