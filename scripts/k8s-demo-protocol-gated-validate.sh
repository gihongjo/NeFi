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

if ! bool_enabled RUN_SOAK "$RUN_SOAK"; then
  echo "RUN_SOAK must be enabled for gated validation because protocol-gate-check requires soak evidence" >&2
  echo "use demo-protocol-validate for no-soak protocol checks" >&2
  exit 2
fi

validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES" "$MAX_AGENT_CPU_MILLICORES"
validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB" "$MAX_AGENT_MEMORY_MIB"
validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES" "$MAX_SERVER_CPU_MILLICORES"
validate_required_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB" "$MAX_SERVER_MEMORY_MIB"

if [ -z "$LOG" ]; then
  LOG="${TMPDIR:-/tmp}/nefi-${PROTOCOL}-validate-$(date +%Y%m%d%H%M%S).log"
fi

mkdir -p "$(dirname "$LOG")"
: >"$LOG"

echo "[demo] gated validation protocol=${PROTOCOL} run_soak=${RUN_SOAK}"
echo "[demo] resource budget agent_cpu_m=${MAX_AGENT_CPU_MILLICORES} agent_mem_mib=${MAX_AGENT_MEMORY_MIB} server_cpu_m=${MAX_SERVER_CPU_MILLICORES} server_mem_mib=${MAX_SERVER_MEMORY_MIB}"
echo "[demo] capturing validation evidence to ${LOG}"

if bool_enabled NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT "$SCHEMA_PREFLIGHT"; then
  echo "[demo] preflight live edge latency schema"
  set +e
  KUBECTL="$KUBECTL" NEFI_NAMESPACE="$NEFI_NAMESPACE" DEMO_NAMESPACE="$DEMO_NAMESPACE" scripts/k8s-latency-schema-check.sh 2>&1 | tee -a "$LOG"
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
