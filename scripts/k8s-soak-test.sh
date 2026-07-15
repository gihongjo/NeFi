#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
DEMO_NAMESPACE="${DEMO_NAMESPACE:-nefi-demo}"
DURATION_SECONDS="${NEFI_SOAK_DURATION_SECONDS:-1800}"
MAX_DROP_DELTA="${NEFI_SOAK_MAX_DROP_DELTA:-0}"
LOCAL_PORT="${NEFI_SOAK_LOCAL_PORT:-18091}"
RUN_SMOKE="${NEFI_SOAK_RUN_SMOKE:-1}"
SMOKE_WAIT_SECONDS="${NEFI_SOAK_SMOKE_WAIT_SECONDS:-120}"
SMOKE_LOCAL_PORT="${NEFI_SOAK_SMOKE_LOCAL_PORT:-18080}"
SMOKE_OUTPUT="${NEFI_SOAK_SMOKE_OUTPUT:-summary}"
OVERHEAD_OUTPUT="${NEFI_SOAK_OVERHEAD_OUTPUT:-summary}"
OVERHEAD_PROTOCOL="${NEFI_SOAK_OVERHEAD_PROTOCOL:-${NEFI_OVERHEAD_PROTOCOL:-base}}"
MAX_AGENT_CPU_MILLICORES="${NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES:-}"
MAX_AGENT_MEMORY_MIB="${NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB:-}"
MAX_SERVER_CPU_MILLICORES="${NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES:-}"
MAX_SERVER_MEMORY_MIB="${NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB:-}"
RESTART_NAMESPACES="${NEFI_SOAK_RESTART_NAMESPACES:-${NEFI_NAMESPACE},${DEMO_NAMESPACE},kube-system,calico-system,tigera-operator}"
SMOKE_EXPECT_SQL="${NEFI_SMOKE_EXPECT_SQL:-0}"
SMOKE_EXPECT_KAFKA="${NEFI_SMOKE_EXPECT_KAFKA:-0}"
SMOKE_EXPECT_AMQP="${NEFI_SMOKE_EXPECT_AMQP:-0}"
SMOKE_EXPECT_NATS="${NEFI_SMOKE_EXPECT_NATS:-0}"
SMOKE_EXPECT_MONGO="${NEFI_SMOKE_EXPECT_MONGO:-0}"
SMOKE_EXPECT_CASSANDRA="${NEFI_SMOKE_EXPECT_CASSANDRA:-0}"
SMOKE_EXPECT_POSTGRES="${NEFI_SMOKE_EXPECT_POSTGRES:-}"
SMOKE_EXPECT_MYSQL="${NEFI_SMOKE_EXPECT_MYSQL:-}"
SMOKE_MYSQL_SRC="${NEFI_SMOKE_MYSQL_SRC:-}"
SMOKE_MYSQL_DST_CONTAINS="${NEFI_SMOKE_MYSQL_DST_CONTAINS:-}"
SMOKE_CASSANDRA_SRC="${NEFI_SMOKE_CASSANDRA_SRC:-}"
SMOKE_CASSANDRA_DST_CONTAINS="${NEFI_SMOKE_CASSANDRA_DST_CONTAINS:-}"

case "$SMOKE_OUTPUT" in
  full|summary)
    ;;
  *)
    echo "[soak] NEFI_SOAK_SMOKE_OUTPUT must be full or summary, got: ${SMOKE_OUTPUT}" >&2
    exit 2
    ;;
esac

case "$OVERHEAD_OUTPUT" in
  full|summary)
    ;;
  *)
    echo "[soak] NEFI_SOAK_OVERHEAD_OUTPUT must be full or summary, got: ${OVERHEAD_OUTPUT}" >&2
    exit 2
    ;;
esac

if [[ ! "$OVERHEAD_PROTOCOL" =~ ^[A-Za-z0-9_.-]+$ ]]; then
  echo "[soak] NEFI_SOAK_OVERHEAD_PROTOCOL must be a safe label matching [A-Za-z0-9_.-]+, got: ${OVERHEAD_PROTOCOL}" >&2
  exit 2
fi

validate_positive_integer() {
  local name="$1"
  local value="$2"

  if [[ ! "$value" =~ ^[1-9][0-9]*$ ]]; then
    echo "[soak] ${name} must be a positive integer, got: ${value}" >&2
    exit 2
  fi
}

validate_nonnegative_integer() {
  local name="$1"
  local value="$2"

  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "[soak] ${name} must be a non-negative integer, got: ${value}" >&2
    exit 2
  fi
}

validate_optional_nonnegative_number() {
  local name="$1"
  local value="$2"

  if [ -z "$value" ]; then
    return 0
  fi
  if [[ ! "$value" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    echo "[soak] ${name} must be a non-negative number, got: ${value}" >&2
    exit 2
  fi
}

validate_positive_integer "NEFI_SOAK_DURATION_SECONDS" "$DURATION_SECONDS"
validate_nonnegative_integer "NEFI_SOAK_MAX_DROP_DELTA" "$MAX_DROP_DELTA"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES" "$MAX_AGENT_CPU_MILLICORES"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB" "$MAX_AGENT_MEMORY_MIB"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES" "$MAX_SERVER_CPU_MILLICORES"
validate_optional_nonnegative_number "NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB" "$MAX_SERVER_MEMORY_MIB"

before_restarts="$(mktemp)"
after_restarts="$(mktemp)"

cleanup() {
  rm -f "$before_restarts" "$after_restarts"
}
trap cleanup EXIT INT TERM

collect_restarts() {
  local pods_json
  pods_json="$(mktemp)"
  "$KUBECTL" get pods -A -o json >"$pods_json"
  python3 - "$RESTART_NAMESPACES" "$pods_json" <<'PY'
import json
import sys

namespaces = {ns.strip() for ns in sys.argv[1].split(",") if ns.strip()}
with open(sys.argv[2], "r", encoding="utf-8") as f:
    payload = json.load(f)
out = {}

for item in payload.get("items", []):
    meta = item.get("metadata") or {}
    status = item.get("status") or {}
    namespace = meta.get("namespace") or ""
    if namespaces and namespace not in namespaces:
        continue
    pod = meta.get("name") or ""
    for group in ("initContainerStatuses", "containerStatuses"):
        for container in status.get(group) or []:
            name = container.get("name") or ""
            key = f"{namespace}/{pod}/{name}"
            out[key] = int(container.get("restartCount") or 0)

print(json.dumps(out, sort_keys=True))
PY
  rm -f "$pods_json"
}

print_resources() {
  echo "[soak] pod resources, if metrics-server is available"
  IFS=',' read -r -a namespaces <<<"$RESTART_NAMESPACES"
  for ns in "${namespaces[@]}"; do
    ns="${ns//[[:space:]]/}"
    if [ -z "$ns" ]; then
      continue
    fi
    if ! "$KUBECTL" get namespace "$ns" >/dev/null 2>&1; then
      continue
    fi
    echo "[soak] namespace=${ns}"
    "$KUBECTL" top pods -n "$ns" --no-headers 2>/dev/null || true
  done
}

run_smoke_check() {
  local phase="$1"

  if [ "$RUN_SMOKE" = "0" ]; then
    echo "[soak] smoke check ${phase}: skipped because NEFI_SOAK_RUN_SMOKE=0"
    return 0
  fi

  echo "[soak] smoke check ${phase}: verifying demo topology"
  KUBECTL="$KUBECTL" \
  NEFI_NAMESPACE="$NEFI_NAMESPACE" \
  DEMO_NAMESPACE="$DEMO_NAMESPACE" \
  NEFI_SMOKE_WAIT_SECONDS="$SMOKE_WAIT_SECONDS" \
  NEFI_SMOKE_LOCAL_PORT="$SMOKE_LOCAL_PORT" \
  NEFI_SMOKE_OUTPUT="$SMOKE_OUTPUT" \
  NEFI_SMOKE_EXPECT_SQL="$SMOKE_EXPECT_SQL" \
  NEFI_SMOKE_EXPECT_KAFKA="$SMOKE_EXPECT_KAFKA" \
  NEFI_SMOKE_EXPECT_AMQP="$SMOKE_EXPECT_AMQP" \
  NEFI_SMOKE_EXPECT_NATS="$SMOKE_EXPECT_NATS" \
  NEFI_SMOKE_EXPECT_MONGO="$SMOKE_EXPECT_MONGO" \
  NEFI_SMOKE_EXPECT_CASSANDRA="$SMOKE_EXPECT_CASSANDRA" \
  NEFI_SMOKE_EXPECT_POSTGRES="$SMOKE_EXPECT_POSTGRES" \
  NEFI_SMOKE_EXPECT_MYSQL="$SMOKE_EXPECT_MYSQL" \
  NEFI_SMOKE_MYSQL_SRC="$SMOKE_MYSQL_SRC" \
  NEFI_SMOKE_MYSQL_DST_CONTAINS="$SMOKE_MYSQL_DST_CONTAINS" \
  NEFI_SMOKE_CASSANDRA_SRC="$SMOKE_CASSANDRA_SRC" \
  NEFI_SMOKE_CASSANDRA_DST_CONTAINS="$SMOKE_CASSANDRA_DST_CONTAINS" \
    scripts/k8s-smoke-test.sh
}

compare_restarts() {
  python3 - "$before_restarts" "$after_restarts" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    before = json.load(f)
with open(sys.argv[2], "r", encoding="utf-8") as f:
    after = json.load(f)

failures = []
for key, after_count in sorted(after.items()):
    before_count = int(before.get(key, 0))
    if int(after_count) > before_count:
        failures.append({
            "container": key,
            "before": before_count,
            "after": int(after_count),
            "delta": int(after_count) - before_count,
        })

summary = {
    "checked_containers": len(after),
    "restart_failures": failures,
}

if failures:
    print("[soak] FAIL: container restart count increased")
    print(json.dumps(summary, indent=2, sort_keys=True))
    sys.exit(1)

print("[soak] restart check PASS")
print(json.dumps(summary, indent=2, sort_keys=True))
PY
}

print_soak_summary() {
  python3 - "$before_restarts" "$after_restarts" "$DURATION_SECONDS" "$MAX_DROP_DELTA" "$RUN_SMOKE" "$SMOKE_WAIT_SECONDS" "$SMOKE_OUTPUT" "$OVERHEAD_OUTPUT" "$OVERHEAD_PROTOCOL" "$RESTART_NAMESPACES" "$SMOKE_EXPECT_SQL" "$SMOKE_EXPECT_KAFKA" "$SMOKE_EXPECT_AMQP" "$SMOKE_EXPECT_NATS" "$SMOKE_EXPECT_MONGO" "$SMOKE_EXPECT_CASSANDRA" "$SMOKE_EXPECT_POSTGRES" "$SMOKE_EXPECT_MYSQL" "$SMOKE_MYSQL_SRC" "$SMOKE_MYSQL_DST_CONTAINS" "$SMOKE_CASSANDRA_SRC" "$SMOKE_CASSANDRA_DST_CONTAINS" "$MAX_AGENT_CPU_MILLICORES" "$MAX_AGENT_MEMORY_MIB" "$MAX_SERVER_CPU_MILLICORES" "$MAX_SERVER_MEMORY_MIB" <<'PY'
import json
import sys


def boolish(value):
    return str(value).strip().lower() in {"1", "true", "yes", "on"}


def maybe_int(value):
    try:
        return int(value)
    except ValueError:
        return value


def maybe_number(value):
    value = str(value).strip()
    if value == "":
        return None
    parsed = float(value)
    if parsed.is_integer():
        return int(parsed)
    return parsed


def compact_thresholds(values):
    names = [
        "agent_cpu_millicores",
        "agent_memory_mib",
        "server_cpu_millicores",
        "server_memory_mib",
    ]
    out = {}
    for name, value in zip(names, values):
        parsed = maybe_number(value)
        if parsed is not None:
            out[name] = parsed
    return out


with open(sys.argv[1], "r", encoding="utf-8") as f:
    before = json.load(f)
with open(sys.argv[2], "r", encoding="utf-8") as f:
    after = json.load(f)

restart_failures = []
for key, after_count in sorted(after.items()):
    before_count = int(before.get(key, 0))
    after_count = int(after_count)
    if after_count > before_count:
        restart_failures.append({
            "container": key,
            "before": before_count,
            "after": after_count,
            "delta": after_count - before_count,
        })

summary = {
    "status": "pass",
    "protocol": sys.argv[9],
    "duration_seconds": maybe_int(sys.argv[3]),
    "max_drop_delta": maybe_int(sys.argv[4]),
    "restart_namespaces": [ns.strip() for ns in sys.argv[10].split(",") if ns.strip()],
    "restart_check": {
        "checked_containers": len(after),
        "failures": restart_failures,
    },
    "smoke": {
        "enabled": sys.argv[5] != "0",
        "wait_seconds": maybe_int(sys.argv[6]),
        "output": sys.argv[7],
        "expectations": {
            "sql": boolish(sys.argv[11]),
            "kafka": boolish(sys.argv[12]),
            "amqp": boolish(sys.argv[13]),
            "nats": boolish(sys.argv[14]),
            "mongo": boolish(sys.argv[15]),
            "cassandra": boolish(sys.argv[16]),
            "postgres": boolish(sys.argv[17]) if sys.argv[17] else boolish(sys.argv[11]),
            "mysql": boolish(sys.argv[18]) if sys.argv[18] else boolish(sys.argv[11]),
        },
        "mysql_source": sys.argv[19],
        "mysql_target_contains": sys.argv[20],
        "cassandra_source": sys.argv[21],
        "cassandra_target_contains": sys.argv[22],
    },
    "overhead": {
        "output": sys.argv[8],
        "protocol": sys.argv[9],
        "resource_thresholds": compact_thresholds(sys.argv[23:27]),
    },
    "failures": restart_failures,
}

print("[soak] summary")
print(json.dumps(summary, indent=2, sort_keys=True))
PY
}

echo "[soak] duration=${DURATION_SECONDS}s max_drop_delta=${MAX_DROP_DELTA}"
echo "[soak] restart namespaces=${RESTART_NAMESPACES}"
echo "[soak] run_smoke=${RUN_SMOKE} smoke_wait=${SMOKE_WAIT_SECONDS}s smoke_output=${SMOKE_OUTPUT}"
echo "[soak] smoke expectations sql=${SMOKE_EXPECT_SQL} kafka=${SMOKE_EXPECT_KAFKA} amqp=${SMOKE_EXPECT_AMQP} nats=${SMOKE_EXPECT_NATS} mongo=${SMOKE_EXPECT_MONGO} cassandra=${SMOKE_EXPECT_CASSANDRA}"
echo "[soak] overhead_output=${OVERHEAD_OUTPUT} overhead_protocol=${OVERHEAD_PROTOCOL}"
echo "[soak] overhead resource thresholds agent_cpu_m=${MAX_AGENT_CPU_MILLICORES:-unset} agent_mem_mib=${MAX_AGENT_MEMORY_MIB:-unset} server_cpu_m=${MAX_SERVER_CPU_MILLICORES:-unset} server_mem_mib=${MAX_SERVER_MEMORY_MIB:-unset}"

run_smoke_check "before"

echo "[soak] collecting restart baseline"
collect_restarts >"$before_restarts"
print_resources

echo "[soak] running overhead delta check for ${DURATION_SECONDS}s"
KUBECTL="$KUBECTL" \
NEFI_NAMESPACE="$NEFI_NAMESPACE" \
NEFI_OVERHEAD_DURATION_SECONDS="$DURATION_SECONDS" \
NEFI_OVERHEAD_MAX_DROP_DELTA="$MAX_DROP_DELTA" \
NEFI_OVERHEAD_LOCAL_PORT="$LOCAL_PORT" \
NEFI_OVERHEAD_OUTPUT="$OVERHEAD_OUTPUT" \
NEFI_OVERHEAD_PROTOCOL="$OVERHEAD_PROTOCOL" \
NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$MAX_AGENT_CPU_MILLICORES" \
NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$MAX_AGENT_MEMORY_MIB" \
NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$MAX_SERVER_CPU_MILLICORES" \
NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$MAX_SERVER_MEMORY_MIB" \
  scripts/k8s-overhead-check.sh

echo "[soak] collecting restart results"
collect_restarts >"$after_restarts"
compare_restarts
print_resources
run_smoke_check "after"
print_soak_summary

echo "[soak] PASS"
