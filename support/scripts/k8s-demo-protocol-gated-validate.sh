#!/usr/bin/env bash
set -euo pipefail

MAKE_BIN="${MAKE_BIN:-make}"
KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
RUN_SOAK="${RUN_SOAK:-1}"
PROTOCOL="${PROTOCOL:-${1:-}}"
LOG="${LOG:-${NEFI_PROTOCOL_GATE_LOG:-}}"
MAX_AGENT_CPU_MILLICORES="${NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES:-}"
MAX_AGENT_MEMORY_MIB="${NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB:-}"
MAX_SERVER_CPU_MILLICORES="${NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES:-}"
MAX_SERVER_MEMORY_MIB="${NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB:-}"
SCHEMA_PREFLIGHT="${NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT:-1}"
STALE_PREFLIGHT="${NEFI_PROTOCOL_GATE_STALE_PREFLIGHT:-1}"
STALE_ATTEMPTS="${NEFI_PROTOCOL_GATE_STALE_ATTEMPTS:-12}"
STALE_DELAY_SECONDS="${NEFI_PROTOCOL_GATE_STALE_DELAY_SECONDS:-30}"
SMOKE_WINDOW_SECONDS="${NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS:-120}"

usage() {
  echo "usage: PROTOCOL=sql|mysql-live|kafka|kafka-live|amqp|nats|mongo|cassandra|cassandra-live RUN_SOAK=1 LOG=/tmp/nefi-protocol.log NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 $0" >&2
  echo "       $0 sql|mysql-live|kafka|kafka-live|amqp|nats|mongo|cassandra|cassandra-live" >&2
}

bool_enabled() {
  local name="$1"
  local value="$2"
  case "${value,,}" in
    1|true|yes|on)
      return 0
      ;;
    0|false|no|off)
      return 1
      ;;
    *)
      echo "${name} must be 0/1 or true/false" >&2
      exit 2
      ;;
  esac
}

validate_required_nonnegative_number() {
  local name="$1"
  local value="$2"

  if [ -z "$value" ]; then
    echo "${name} is required for gated validation resource budget evidence" >&2
    exit 2
  fi
  if [[ ! "$value" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    echo "${name} must be a non-negative number, got: ${value}" >&2
    exit 2
  fi
}

validate_required_positive_integer() {
  local name="$1"
  local value="$2"

  if [[ ! "$value" =~ ^[0-9]+$ ]] || (( value <= 0 )); then
    echo "${name} must be a positive integer, got: ${value}" >&2
    exit 2
  fi
}

safe_protocol_label() {
  local value="$1"
  if [[ ! "$value" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    echo "PROTOCOL must be a safe label matching [A-Za-z0-9_.-]+, got: ${value}" >&2
    exit 2
  fi
}

validate_supported_protocol() {
  case "$PROTOCOL" in
    sql|postgresql|mysql|mysql-live|kafka|kafka-live|amqp|nats|mongo|mongodb|cassandra|cql|cassandra-live|cql-live)
      return 0
      ;;
    *)
      echo "unsupported PROTOCOL=${PROTOCOL}; use sql|mysql-live|kafka|kafka-live|amqp|nats|mongo|cassandra|cassandra-live" >&2
      exit 2
      ;;
  esac
}

if [ -z "$PROTOCOL" ]; then
  usage
  exit 2
fi
safe_protocol_label "$PROTOCOL"
validate_supported_protocol

if ! bool_enabled RUN_SOAK "$RUN_SOAK"; then
  echo "RUN_SOAK must be enabled for gated validation because protocol-gate-check requires soak evidence" >&2
  echo "use demo-protocol-validate for no-soak protocol checks" >&2
  exit 2
fi

validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES" "$MAX_AGENT_CPU_MILLICORES"
validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB" "$MAX_AGENT_MEMORY_MIB"
validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES" "$MAX_SERVER_CPU_MILLICORES"
validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB" "$MAX_SERVER_MEMORY_MIB"
validate_required_positive_integer "NEFI_PROTOCOL_GATE_STALE_ATTEMPTS" "$STALE_ATTEMPTS"
validate_required_positive_integer "NEFI_PROTOCOL_GATE_STALE_DELAY_SECONDS" "$STALE_DELAY_SECONDS"
validate_required_positive_integer "NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS" "$SMOKE_WINDOW_SECONDS"
if (( SMOKE_WINDOW_SECONDS > 300 )); then
  echo "NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS must be <= 300, got: ${SMOKE_WINDOW_SECONDS}" >&2
  exit 2
fi

if [ -z "$LOG" ]; then
  LOG="${TMPDIR:-/tmp}/nefi-${PROTOCOL}-validate-$(date +%Y%m%d%H%M%S).log"
fi

mkdir -p "$(dirname "$LOG")"
: >"$LOG"

smoke_optional_window_clean() {
  local path="$1"
  python3 - "$path" <<'PY'
import json
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
decoder = json.JSONDecoder()
objects = []
pos = 0
while True:
    start = text.find("{", pos)
    if start < 0:
        break
    try:
        obj, end = decoder.raw_decode(text[start:])
    except json.JSONDecodeError:
        pos = start + 1
        continue
    if isinstance(obj, dict):
        objects.append(obj)
    pos = start + end

summary = None
for obj in reversed(objects):
    if isinstance(obj.get("checks"), dict) and "stale_optional_topology_edges" in obj:
        summary = obj
        break

if summary is None:
    print("[demo] stale preflight could not find smoke summary", file=sys.stderr)
    sys.exit(2)

dirty = {
    key: summary.get(key)
    for key in (
        "missing_expected_optional_protocols",
        "unexpected_optional_api_events",
        "stale_optional_topology_edges",
    )
    if summary.get(key)
}
if dirty:
    print("[demo] optional protocol topology window still dirty: " + json.dumps(dirty, sort_keys=True))
    sys.exit(1)

print("[demo] optional protocol topology window clean")
PY
}

wait_for_optional_window_clean() {
  local attempt
  local smoke_log
  local smoke_rc

  echo "[demo] preflight optional protocol topology window cleanup"
  for ((attempt = 1; attempt <= STALE_ATTEMPTS; attempt++)); do
    echo "[demo] stale topology preflight attempt ${attempt}/${STALE_ATTEMPTS}"
    smoke_log="$(mktemp "${TMPDIR:-/tmp}/nefi-stale-preflight.XXXXXX")"
    set +e
    KUBECTL="$KUBECTL" \
      NEFI_NAMESPACE="$NEFI_NAMESPACE" \
      DEMO_NAMESPACE="$DEMO_NAMESPACE" \
      NEFI_SMOKE_OUTPUT=summary \
      NEFI_SMOKE_TOPOLOGY_WINDOW_SECONDS="$SMOKE_WINDOW_SECONDS" \
      NEFI_SMOKE_EDGE_LATENCY_WINDOW_SECONDS="$SMOKE_WINDOW_SECONDS" \
      support/scripts/k8s-smoke-test.sh >"$smoke_log" 2>&1
    smoke_rc="$?"
    set -e
    tee -a "$LOG" <"$smoke_log"
    if (( smoke_rc != 0 )); then
      echo "[demo] stale topology preflight smoke failed; log=${LOG}" >&2
      rm -f "$smoke_log"
      exit "$smoke_rc"
    fi
    if smoke_optional_window_clean "$smoke_log" 2>&1 | tee -a "$LOG"; then
      rm -f "$smoke_log"
      return 0
    fi
    rm -f "$smoke_log"
    if (( attempt < STALE_ATTEMPTS )); then
      sleep "$STALE_DELAY_SECONDS"
    fi
  done
  echo "[demo] optional protocol topology window did not become clean after ${STALE_ATTEMPTS} attempts; log=${LOG}" >&2
  exit 1
}

echo "[demo] gated validation protocol=${PROTOCOL} run_soak=${RUN_SOAK}"
echo "[demo] resource budget agent_cpu_m=${MAX_AGENT_CPU_MILLICORES} agent_mem_mib=${MAX_AGENT_MEMORY_MIB} server_cpu_m=${MAX_SERVER_CPU_MILLICORES} server_mem_mib=${MAX_SERVER_MEMORY_MIB}"
echo "[demo] smoke validation window=${SMOKE_WINDOW_SECONDS}s"
echo "[demo] capturing validation evidence to ${LOG}"

export NEFI_SMOKE_TOPOLOGY_WINDOW_SECONDS="$SMOKE_WINDOW_SECONDS"
export NEFI_SMOKE_EDGE_LATENCY_WINDOW_SECONDS="$SMOKE_WINDOW_SECONDS"

if bool_enabled NEFI_PROTOCOL_GATE_STALE_PREFLIGHT "$STALE_PREFLIGHT"; then
  wait_for_optional_window_clean
else
  echo "[demo] skipping optional protocol topology window preflight"
fi

if bool_enabled NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT "$SCHEMA_PREFLIGHT"; then
  echo "[demo] preflight live edge latency schema"
  set +e
  KUBECTL="$KUBECTL" NEFI_NAMESPACE="$NEFI_NAMESPACE" DEMO_NAMESPACE="$DEMO_NAMESPACE" support/scripts/k8s-latency-schema-check.sh 2>&1 | tee -a "$LOG"
  preflight_rc="${PIPESTATUS[0]}"
  set -e
  if (( preflight_rc != 0 )); then
    echo "[demo] live edge latency schema preflight failed; log=${LOG}" >&2
    exit "$preflight_rc"
  fi
else
  echo "[demo] skipping live edge latency schema preflight"
fi

set +e
"$MAKE_BIN" demo-protocol-validate \
  KUBECTL="$KUBECTL" \
  KUBE_NAMESPACE="$NEFI_NAMESPACE" \
  DEMO_NAMESPACE="$DEMO_NAMESPACE" \
  PROTOCOL="$PROTOCOL" \
  RUN_SOAK="$RUN_SOAK" \
  NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU_MILLICORES" \
  NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$MAX_AGENT_MEMORY_MIB" \
  NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$MAX_SERVER_CPU_MILLICORES" \
  NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$MAX_SERVER_MEMORY_MIB" 2>&1 | tee -a "$LOG"
validate_rc="${PIPESTATUS[0]}"
set -e

if (( validate_rc != 0 )); then
  echo "[demo] gated validation failed before gate check; log=${LOG}" >&2
  exit "$validate_rc"
fi

"$MAKE_BIN" protocol-gate-check PROTOCOL="$PROTOCOL" LOG="$LOG"

echo "[demo] gated validation PASS protocol=${PROTOCOL} log=${LOG}"
