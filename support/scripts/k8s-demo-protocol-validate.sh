#!/usr/bin/env bash
set -euo pipefail

MAKE_BIN="${MAKE_BIN:-make}"
KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
RUN_SOAK="${RUN_SOAK:-1}"
PROTOCOL="${PROTOCOL:-${1:-}}"

usage() {
  echo "usage: PROTOCOL=sql|mysql-live|kafka|kafka-live|amqp|nats|mongo|cassandra|cassandra-live RUN_SOAK=0|1 $0" >&2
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

case "$PROTOCOL" in
  sql|postgresql|mysql)
    canonical_protocol="sql"
    toggle_protocol="sql"
    target_prefix="demo-sql"
    ;;
  mysql-live)
    canonical_protocol="mysql-live"
    toggle_protocol="sql"
    target_prefix="demo-mysql-live"
    ;;
  kafka)
    canonical_protocol="kafka"
    toggle_protocol="kafka"
    target_prefix="demo-kafka"
    ;;
  kafka-live)
    canonical_protocol="kafka-live"
    toggle_protocol="kafka"
    target_prefix="demo-kafka-live"
    ;;
  amqp)
    canonical_protocol="amqp"
    toggle_protocol="amqp"
    target_prefix="demo-amqp"
    ;;
  nats)
    canonical_protocol="nats"
    toggle_protocol="nats"
    target_prefix="demo-nats"
    ;;
  mongo|mongodb)
    canonical_protocol="mongo"
    toggle_protocol="mongo"
    target_prefix="demo-mongo"
    ;;
  cassandra|cql)
    canonical_protocol="cassandra"
    toggle_protocol="cassandra"
    target_prefix="demo-cassandra"
    ;;
  cassandra-live|cql-live)
    canonical_protocol="cassandra-live"
    toggle_protocol="cassandra"
    target_prefix="demo-cassandra-live"
    ;;
  "")
    usage
    exit 2
    ;;
  *)
    echo "unsupported PROTOCOL=${PROTOCOL}; use sql|mysql-live|kafka|kafka-live|amqp|nats|mongo|cassandra|cassandra-live" >&2
    exit 2
    ;;
esac

run_soak=0
if bool_enabled RUN_SOAK "$RUN_SOAK"; then
  run_soak=1
fi

run_make() {
  echo "[demo] make $*"
  "$MAKE_BIN" "$@" \
    KUBECTL="$KUBECTL" \
    KUBE_NAMESPACE="$NEFI_NAMESPACE" \
    DEMO_NAMESPACE="$DEMO_NAMESPACE"
}

cleanup() {
  local rc="$?"
  local cleanup_rc=0
  trap - EXIT
  set +e

  echo "[demo] cleanup ${canonical_protocol} workloads and disable ${toggle_protocol} semantic"
  run_make "${target_prefix}-down" || cleanup_rc="$?"
  run_make demo-protocol-disable PROTOCOL="$toggle_protocol" || cleanup_rc="$?"

  if (( rc == 0 && cleanup_rc != 0 )); then
    exit "$cleanup_rc"
  fi
  exit "$rc"
}

trap cleanup EXIT INT TERM

echo "[demo] validating ${canonical_protocol} optional protocol pipeline"
run_make demo-protocol-enable PROTOCOL="$toggle_protocol"
run_make "${target_prefix}-up"
run_make "${target_prefix}-test"
run_make "${target_prefix}-overhead"

if (( run_soak )); then
  run_make "${target_prefix}-soak"
else
  echo "[demo] skipping ${canonical_protocol} soak because RUN_SOAK=${RUN_SOAK}"
fi
