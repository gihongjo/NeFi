#!/usr/bin/env bash
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NEFI_NAMESPACE="${NEFI_NAMESPACE:-nefi}"
NEFI_AGENT_DAEMONSET="${NEFI_AGENT_DAEMONSET:-nefi-agent}"
NEFI_AGENT_CONTAINER="${NEFI_AGENT_CONTAINER:-nefi-agent}"
NEFI_AGENT_CONFIGMAP="${NEFI_AGENT_CONFIGMAP:-nefi-agent-config}"
NEFI_AGENT_LABEL_SELECTOR="${NEFI_AGENT_LABEL_SELECTOR:-app=nefi-agent}"
NEFI_AGENT_ROLLOUT_TIMEOUT="${NEFI_AGENT_ROLLOUT_TIMEOUT:-180s}"
NEFI_PROTOCOL_CLEANUP_VERIFY_BPF_FILTER="${NEFI_PROTOCOL_CLEANUP_VERIFY_BPF_FILTER:-1}"
NEFI_PROTOCOL_CLEANUP_LOG_SINCE="${NEFI_PROTOCOL_CLEANUP_LOG_SINCE:-5m}"
NEFI_PROTOCOL_CLEANUP_LOG_TAIL="${NEFI_PROTOCOL_CLEANUP_LOG_TAIL:-200}"
NEFI_PROTOCOL_CLEANUP_LOG_ATTEMPTS="${NEFI_PROTOCOL_CLEANUP_LOG_ATTEMPTS:-12}"
NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS="${NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS:-2}"
NEFI_PROTOCOL_CLEANUP_EXPECTED_BPF_FILTER="${NEFI_PROTOCOL_CLEANUP_EXPECTED_BPF_FILTER:-HTTP,HTTP2,DNS,Redis}"

usage() {
  echo "usage: PROTOCOL=sql|kafka|amqp|nats|mongo|cassandra $0 check|require-enabled|enable|disable" >&2
  echo "       $0 check|require-enabled|enable|disable sql|kafka|amqp|nats|mongo|cassandra" >&2
}

action="${1:-}"
protocol="${PROTOCOL:-${2:-}}"

bool_enabled() {
  local name="$1"
  local value="$2"
  local lower_value
  lower_value="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')"
  case "$lower_value" in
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
cleanup_log_since_time=""
if [[ "$action" == "disable" ]]; then
  cleanup_log_since_time="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
fi
"$KUBECTL" -n "$NEFI_NAMESPACE" rollout restart "daemonset/${NEFI_AGENT_DAEMONSET}"
if [[ "$action" == "disable" ]]; then
  rollout_restart_time="$("$KUBECTL" -n "$NEFI_NAMESPACE" get daemonset "$NEFI_AGENT_DAEMONSET" -o 'jsonpath={.spec.template.metadata.annotations.kubectl\.kubernetes\.io/restartedAt}' 2>/dev/null || true)"
  if [[ "$rollout_restart_time" != "" ]]; then
    cleanup_log_since_time="$rollout_restart_time"
  fi
fi
"$KUBECTL" -n "$NEFI_NAMESPACE" rollout status "daemonset/${NEFI_AGENT_DAEMONSET}" --timeout="$NEFI_AGENT_ROLLOUT_TIMEOUT"

if [[ "$action" != "disable" ]]; then
  exit 0
fi

verify_bpf_filter=0
if bool_enabled NEFI_PROTOCOL_CLEANUP_VERIFY_BPF_FILTER "$NEFI_PROTOCOL_CLEANUP_VERIFY_BPF_FILTER"; then
  verify_bpf_filter=1
fi

"$KUBECTL" -n "$NEFI_NAMESPACE" get configmap "$NEFI_AGENT_CONFIGMAP" -o json >"$tmp_dir/configmap-after.json"
: >"$tmp_dir/agent-bpf-filters.tsv"
: >"$tmp_dir/agent-bpf-filter-errors.txt"

if (( verify_bpf_filter )); then
  "$KUBECTL" -n "$NEFI_NAMESPACE" get pods -l "$NEFI_AGENT_LABEL_SELECTOR" -o json >"$tmp_dir/agent-pods.json"
  python3 - "$tmp_dir/agent-pods.json" <<'PY' >"$tmp_dir/agent-pods.txt"
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    pods = json.load(f)
for item in pods.get("items") or []:
    name = (item.get("metadata") or {}).get("name")
    if name:
        print(name)
PY

  while IFS= read -r pod; do
    [[ "$pod" == "" ]] && continue
    safe_pod="${pod//[^A-Za-z0-9_.-]/_}"
    filter=""
    last_error=""
    for _ in $(seq 1 "$NEFI_PROTOCOL_CLEANUP_LOG_ATTEMPTS"); do
      log_since_args=(--since="$NEFI_PROTOCOL_CLEANUP_LOG_SINCE")
      if [[ "$cleanup_log_since_time" != "" ]]; then
        log_since_args=(--since-time="$cleanup_log_since_time")
      fi
      if "$KUBECTL" -n "$NEFI_NAMESPACE" logs "pod/${pod}" -c "$NEFI_AGENT_CONTAINER" "${log_since_args[@]}" --tail="$NEFI_PROTOCOL_CLEANUP_LOG_TAIL" >"$tmp_dir/log-${safe_pod}.txt" 2>"$tmp_dir/log-${safe_pod}.err"; then
        filter="$(sed -n 's/.*BPF protocol filter: //p' "$tmp_dir/log-${safe_pod}.txt" | tail -n 1)"
        if [[ "$filter" != "" ]]; then
          break
        fi
        last_error="BPF protocol filter log not found"
      else
        last_error="$(tr '\n' ' ' <"$tmp_dir/log-${safe_pod}.err")"
      fi
      sleep "$NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS"
    done
    if [[ "$filter" == "" ]]; then
      echo "${pod}: ${last_error:-BPF protocol filter log not found}" >>"$tmp_dir/agent-bpf-filter-errors.txt"
      continue
    fi
    printf '%s\t%s\n' "$pod" "$filter" >>"$tmp_dir/agent-bpf-filters.tsv"
  done <"$tmp_dir/agent-pods.txt"
fi

python3 - \
  "$tmp_dir/configmap-after.json" \
  "$tmp_dir/agent-bpf-filters.tsv" \
  "$tmp_dir/agent-bpf-filter-errors.txt" \
  "$canonical_protocol" \
  "$config_key" \
  "$NEFI_NAMESPACE" \
  "$NEFI_AGENT_DAEMONSET" \
  "$NEFI_AGENT_CONTAINER" \
  "$NEFI_AGENT_CONFIGMAP" \
  "$NEFI_AGENT_LABEL_SELECTOR" \
  "$verify_bpf_filter" \
  "$NEFI_PROTOCOL_CLEANUP_EXPECTED_BPF_FILTER" \
  "$cleanup_log_since_time" <<'PY'
import json
import sys

(
    configmap_path,
    filters_path,
    errors_path,
    canonical_protocol,
    config_key,
    namespace,
    daemonset_name,
    container_name,
    configmap_name,
    label_selector,
    verify_bpf_filter_raw,
    expected_bpf_filter,
    cleanup_log_since_time,
) = sys.argv[1:]

with open(configmap_path, "r", encoding="utf-8") as f:
    configmap = json.load(f)

filters = {}
with open(filters_path, "r", encoding="utf-8") as f:
    for line in f:
        pod, sep, value = line.rstrip("\n").partition("\t")
        if sep:
            filters[pod] = value

with open(errors_path, "r", encoding="utf-8") as f:
    errors = [line.strip() for line in f if line.strip()]

verify_bpf_filter = verify_bpf_filter_raw == "1"
config_value = str((configmap.get("data") or {}).get(config_key, "")).lower()
config_disabled = config_value == "false"
filter_default = (
    verify_bpf_filter
    and bool(filters)
    and not errors
    and all(value == expected_bpf_filter for value in filters.values())
)

failures = []
if not config_disabled:
    failures.append(f"ConfigMap {configmap_name} data.{config_key} is {config_value!r}, want 'false'")
if verify_bpf_filter:
    if not filters:
        failures.append(f"no agent BPF protocol filter logs found for selector {label_selector!r}")
    for pod, value in sorted(filters.items()):
        if value != expected_bpf_filter:
            failures.append(f"pod {pod} BPF protocol filter is {value!r}, want {expected_bpf_filter!r}")
    failures.extend(errors)

summary = {
    "kind": "protocol_cleanup",
    "protocol": canonical_protocol,
    "config_key": config_key,
    "config_value": config_value,
    "config_disabled": config_disabled,
    "namespace": namespace,
    "daemonset": daemonset_name,
    "container": container_name,
    "configmap": configmap_name,
    "agent_label_selector": label_selector,
    "agent_bpf_protocol_filter_checked": verify_bpf_filter,
    "agent_bpf_protocol_filter_expected": expected_bpf_filter,
    "agent_bpf_protocol_filter_since_time": cleanup_log_since_time,
    "agent_bpf_protocol_filter_default": filter_default,
    "agent_bpf_protocol_filters": filters,
    "agent_bpf_protocol_filter_errors": errors,
    "failures": failures,
}

print("[demo] protocol cleanup summary")
print(json.dumps(summary, indent=2, sort_keys=True))
if failures:
    print(f"[demo] protocol cleanup failed for {canonical_protocol}", file=sys.stderr)
    for failure in failures:
        print(f"[demo]   - {failure}", file=sys.stderr)
    sys.exit(1)
PY
