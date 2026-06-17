#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
NEFI_AGENT_DAEMONSET="${NEFI_AGENT_DAEMONSET:-nefi-agent}"
NEFI_AGENT_CONTAINER="${NEFI_AGENT_CONTAINER:-nefi-agent}"
NEFI_AGENT_CONFIGMAP="${NEFI_AGENT_CONFIGMAP:-nefi-agent-config}"
NEFI_AGENT_ROLLOUT_TIMEOUT="${NEFI_AGENT_ROLLOUT_TIMEOUT:-180s}"

usage() {
  echo "usage: PROTOCOL=sql|kafka|amqp|nats|mongo|cassandra $0 check|require-enabled|enable|disable" >&2
  echo "       $0 check|require-enabled|enable|disable sql|kafka|amqp|nats|mongo|cassandra" >&2
}

action="${1:-}"
protocol="${PROTOCOL:-${2:-}}"

case "$action" in
  check)
    desired=""
    action_label="checking"
    ;;
  require-enabled)
    desired=""
    action_label="checking enabled"
    ;;
  enable)
    desired="true"
    action_label="enabling"
    ;;
  disable)
    desired="false"
    action_label="disabling"
    ;;
  *)
    usage
    exit 2
    ;;
esac

case "$protocol" in
  sql|postgresql|mysql)
    canonical_protocol="sql"
    config_key="enable_sql_semantic"
    env_name="NEFI_ENABLE_SQL_SEMANTIC"
    arg_name='--enable-sql-semantic=$(NEFI_ENABLE_SQL_SEMANTIC)'
    ;;
  kafka)
    canonical_protocol="kafka"
    config_key="enable_kafka_semantic"
    env_name="NEFI_ENABLE_KAFKA_SEMANTIC"
    arg_name='--enable-kafka-semantic=$(NEFI_ENABLE_KAFKA_SEMANTIC)'
    ;;
  amqp)
    canonical_protocol="amqp"
    config_key="enable_amqp_semantic"
    env_name="NEFI_ENABLE_AMQP_SEMANTIC"
    arg_name='--enable-amqp-semantic=$(NEFI_ENABLE_AMQP_SEMANTIC)'
    ;;
  nats)
    canonical_protocol="nats"
    config_key="enable_nats_semantic"
    env_name="NEFI_ENABLE_NATS_SEMANTIC"
    arg_name='--enable-nats-semantic=$(NEFI_ENABLE_NATS_SEMANTIC)'
    ;;
  mongo|mongodb)
    canonical_protocol="mongo"
    config_key="enable_mongo_semantic"
    env_name="NEFI_ENABLE_MONGO_SEMANTIC"
    arg_name='--enable-mongo-semantic=$(NEFI_ENABLE_MONGO_SEMANTIC)'
    ;;
  cassandra|cql)
    canonical_protocol="cassandra"
    config_key="enable_cassandra_semantic"
    env_name="NEFI_ENABLE_CASSANDRA_SEMANTIC"
    arg_name='--enable-cassandra-semantic=$(NEFI_ENABLE_CASSANDRA_SEMANTIC)'
    ;;
  *)
    echo "unsupported PROTOCOL=${protocol}; use sql|kafka|amqp|nats|mongo|cassandra" >&2
    exit 2
    ;;
esac

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

echo "[demo] preflight ${NEFI_NAMESPACE}/${NEFI_AGENT_DAEMONSET} consumes ${NEFI_AGENT_CONFIGMAP}/${config_key}"
"$KUBECTL" -n "$NEFI_NAMESPACE" get configmap "$NEFI_AGENT_CONFIGMAP" -o json >"$tmp_dir/configmap.json"
"$KUBECTL" -n "$NEFI_NAMESPACE" get daemonset "$NEFI_AGENT_DAEMONSET" -o json >"$tmp_dir/daemonset.json"

python3 - \
  "$tmp_dir/configmap.json" \
  "$tmp_dir/daemonset.json" \
  "$config_key" \
  "$env_name" \
  "$arg_name" \
  "$NEFI_AGENT_CONTAINER" \
  "$NEFI_AGENT_CONFIGMAP" \
  "$NEFI_NAMESPACE" \
  "$NEFI_AGENT_DAEMONSET" \
  "$action" \
  "$canonical_protocol" <<'PY'
import json
import sys

(
    configmap_path,
    daemonset_path,
    config_key,
    env_name,
    arg_name,
    container_name,
    configmap_name,
    namespace,
    daemonset_name,
    action,
    canonical_protocol,
) = sys.argv[1:]

with open(configmap_path, "r", encoding="utf-8") as f:
    configmap = json.load(f)
with open(daemonset_path, "r", encoding="utf-8") as f:
    daemonset = json.load(f)

manifest_errors = []
data = configmap.get("data") or {}
if config_key not in data:
    manifest_errors.append(f"ConfigMap {configmap_name} is missing data.{config_key}")
elif str(data.get(config_key)).lower() not in ("true", "false"):
    manifest_errors.append(
        f"ConfigMap {configmap_name} data.{config_key} must be true or false, got {data.get(config_key)!r}"
    )

containers = (
    daemonset.get("spec", {})
    .get("template", {})
    .get("spec", {})
    .get("containers", [])
)
container = next((c for c in containers if c.get("name") == container_name), None)
if container is None:
    manifest_errors.append(f"DaemonSet {daemonset_name} is missing container {container_name}")
else:
    args = container.get("args") or []
    if arg_name not in args:
        manifest_errors.append(f"missing arg {arg_name}")

    env = next((e for e in container.get("env") or [] if e.get("name") == env_name), None)
    if env is None:
        manifest_errors.append(f"missing env {env_name}")
    else:
        ref = (
            env.get("valueFrom", {})
            .get("configMapKeyRef", {})
        )
        if ref.get("name") != configmap_name or ref.get("key") != config_key:
            manifest_errors.append(
                f"env {env_name} must read ConfigMap {configmap_name} key {config_key}, "
                f"got name={ref.get('name')!r} key={ref.get('key')!r}"
            )

if manifest_errors:
    print(f"[demo] manifest preflight failed for {namespace}/{daemonset_name}:", file=sys.stderr)
    for error in manifest_errors:
        print(f"[demo]   - {error}", file=sys.stderr)
    print(
        "[demo] Apply the current deploy overlay with make deploy-canary or make deploy-prod before enabling optional protocol semantics.",
        file=sys.stderr,
    )
    sys.exit(1)

if action == "require-enabled" and str(data.get(config_key)).lower() != "true":
    print(f"[demo] protocol enable preflight failed for {namespace}/{daemonset_name}:", file=sys.stderr)
    print(
        f"[demo]   - ConfigMap {configmap_name} data.{config_key} is {data.get(config_key)!r}, want 'true'",
        file=sys.stderr,
    )
    print(
        f"[demo] Run make demo-protocol-enable PROTOCOL={canonical_protocol} before optional protocol smoke/overhead/soak.",
        file=sys.stderr,
    )
    sys.exit(1)

print(
    f"[demo] preflight OK: {namespace}/{daemonset_name} consumes "
    f"{configmap_name}/{config_key} through {env_name}"
)
PY

if [[ "$action" == "check" || "$action" == "require-enabled" ]]; then
  exit 0
fi

echo "[demo] ${action_label} ${canonical_protocol} semantic via ${config_key} in ${NEFI_NAMESPACE}/${NEFI_AGENT_CONFIGMAP}"
"$KUBECTL" -n "$NEFI_NAMESPACE" patch configmap "$NEFI_AGENT_CONFIGMAP" --type merge -p "{\"data\":{\"${config_key}\":\"${desired}\"}}"
"$KUBECTL" -n "$NEFI_NAMESPACE" rollout restart "daemonset/${NEFI_AGENT_DAEMONSET}"
"$KUBECTL" -n "$NEFI_NAMESPACE" rollout status "daemonset/${NEFI_AGENT_DAEMONSET}" --timeout="$NEFI_AGENT_ROLLOUT_TIMEOUT"
