#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

require_text() {
  local file="$1"
  local pattern="$2"
  local description="$3"
  if ! grep -Fq -- "$pattern" "$file"; then
    echo "[ci] missing ${description}: ${pattern} in ${file}" >&2
    exit 1
  fi
}

require_text source/ui/src/lib/topologyGraph.js "metric_state" "edge metric state graph field"
require_text source/ui/src/lib/topologyGraph.js "metadata_only" "metadata-only edge state"
require_text source/ui/src/lib/topologyGraph.js "tcp_only" "TCP-only edge state"
require_text source/ui/src/lib/topologyGraph.js "protocol_only" "unconfirmed protocol observation state"
require_text source/ui/src/pages/Topology.svelte "observation-summary" "bounded observation summary panel"
require_text source/ui/src/pages/Dashboard.svelte "dashboard-observations" "separate observation counter"
require_text source/ui/src/lib/topologyGraph.js "semantic_metric" "semantic metric edge state"
require_text source/ui/src/lib/topologyGraph.js "service_backend" "service backend edge classification"
require_text source/ui/src/lib/topologyGraph.js "latencyEdgeCanFetchDetail" "latency semantic detail fetch guard"
require_text source/ui/src/lib/topologyGraph.js "latencyEdgeMatchesProtocolFilter" "latency protocol edge filter guard"
require_text source/ui/src/lib/protocols.js "PROTOCOL_ATTRIBUTE_KEYS" "protocol attribute allowlist"
require_text source/ui/src/lib/protocols.js "protocolSelectionAllowsSemanticLatency" "TCP-only protocol semantic latency guard"
require_text source/ui/src/api/client.js "params.append('protocol'" "edge latency protocol query"

require_text source/ui/src/pages/Topology.svelte "TCP-only" "TCP-only UI label"
require_text source/ui/src/pages/Topology.svelte "service backend" "service backend UI label"
require_text source/ui/src/pages/Topology.svelte "topology-edge-panel" "edge detail panel test hook"
require_text source/ui/src/pages/Topology.svelte "method-attrs" "topology method attributes UI row"
require_text source/ui/src/pages/Topology.svelte "P50" "topology P50 latency stat"
require_text source/ui/src/pages/Topology.svelte "protocolAttributesText" "topology protocol attribute allowlist usage"
require_text source/ui/src/pages/Topology.svelte "const protocols = [...selectedProtocols]" "topology edge latency protocol snapshot"
require_text source/ui/src/pages/Topology.svelte "fetchEdgeLatency(src, dst, 300, protocols)" "topology edge latency protocol filter"
require_text source/ui/src/pages/Topology.svelte "panel.protocolKey === protocolKey" "topology edge latency protocol race guard"
require_text source/ui/src/pages/Topology.svelte "TCP 필터는 connection hint만 표시합니다." "topology TCP-only protocol filter semantic detail guard"
require_text source/ui/src/pages/Latency.svelte "method-attrs" "latency method attributes UI row"
require_text source/ui/src/pages/Latency.svelte "P50" "latency P50 latency stat"
require_text source/ui/src/pages/Latency.svelte "protocolAttributesText" "latency protocol attribute allowlist usage"
require_text source/ui/src/pages/Latency.svelte "latency-detail-panel" "latency detail panel test hook"
require_text source/ui/src/pages/Latency.svelte "samples_truncated" "latency sample truncation UI"
require_text source/ui/src/pages/Latency.svelte "method_summaries_truncated" "latency method summary truncation UI"
require_text source/ui/src/pages/Latency.svelte "const protocols = [...selectedProtocols]" "latency edge latency protocol snapshot"
require_text source/ui/src/pages/Latency.svelte "fetchEdgeLatency(e.source, e.target, 300, protocols)" "latency edge latency protocol filter"
require_text source/ui/src/pages/Latency.svelte "panel.protocolKey === protocolKey" "latency edge latency protocol race guard"
require_text source/ui/src/pages/Latency.svelte "latencyEdgeCanFetchDetail" "latency TCP-only protocol filter semantic detail guard"
require_text source/ui/src/pages/Dashboard.svelte "protocolDisplayLabel" "dashboard protocol label"
require_text source/ui/src/pages/Dashboard.svelte "protocolFilterOptions" "dashboard protocol filter options"
require_text source/ui/src/pages/Dashboard.svelte "protocolSelectionMatches([endpointProtocol(ep)], selectedProtocols)" "dashboard protocol filter predicate"
require_text source/ui/src/pages/Dashboard.svelte "선택한 프로토콜의 endpoint metric이 없습니다." "dashboard protocol-filter empty state"
require_text source/ui/src/pages/Dashboard.svelte "<th>Protocol</th>" "dashboard protocol column"
require_text source/ui/src/pages/Dashboard.svelte "<th>Operation</th>" "dashboard operation column"
require_text source/ui/src/pages/Dashboard.svelte "<th>Resource</th>" "dashboard resource column"

require_text support/scripts/ui-topology-filter-check.mjs "observed_by: 'service_backend'" "service backend fallback fixture"
require_text support/scripts/ui-topology-filter-check.mjs "metric_state, 'metadata_only'" "metadata-only assertion"
require_text support/scripts/ui-topology-filter-check.mjs "tcpOnlyEdges" "TCP-only summary assertion"
require_text support/scripts/ui-topology-filter-check.mjs "protocolAttributesText" "protocol attribute allowlist assertion"
require_text support/scripts/ui-topology-filter-check.mjs "latencyEdgeCanFetchDetail" "latency semantic detail helper assertion"

require_text support/scripts/ui-topology-screenshot-check.mjs "coloredPixels" "canvas nonblank screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "TCP-only" "TCP-only screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "service backend" "service backend screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "Query / Name" "DNS protocol detail screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "qtype=A" "DNS attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "NXDOMAIN x1" "DNS status distribution screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "Operation / Fingerprint" "SQL protocol detail screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "operation=SELECT" "SQL attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "OK x3" "SQL status distribution screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "table=orders" "SQL table attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "SELECT \\* FROM" "SQL raw query absence screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "command=GET" "Redis attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "api=PRODUCE" "Kafka attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "method=Basic\\.Publish" "AMQP attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "reply_to=_INBOX\\.nefi" "NATS attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "OK x2 · ERROR x1" "NATS status distribution screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "collection=demo_items" "MongoDB attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "keyspace=shop" "Cassandra attribute screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "topology TCP-only protocol filter should not fetch semantic latency detail" "topology TCP-only protocol detail no-fetch assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "latency detail should refetch with the active Kafka protocol filter" "latency protocol-filtered detail refetch assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "p50_ms" "screenshot fixture P50 latency field"
require_text support/scripts/ui-topology-screenshot-check.mjs "latency TCP-only protocol filter should not fetch semantic latency detail" "latency TCP-only protocol detail no-fetch assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "PostgreSQL' }).locator('input').check()" "dashboard PostgreSQL protocol filter screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "선택한 프로토콜의 endpoint metric이 없습니다." "dashboard TCP protocol empty screenshot assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "webSocketTextFrame({ type: 'stats', endpoints: statsPayload.endpoints })" "dashboard WebSocket stats screenshot fixture"
require_text support/scripts/ui-topology-screenshot-check.mjs "dashboardLiveSQLRow" "dashboard WebSocket protocol filter assertion"
require_text support/scripts/ui-topology-screenshot-check.mjs "--single-process" "macOS sandbox screenshot fallback"
require_text support/scripts/ci/test-protocol-registry-drift.sh "protocolFilterOptions" "Go/UI protocol registry drift check"
require_text support/scripts/ci/test-protocol-registry-drift.sh "protocolAttributeKeys" "registry/UI protocol attribute allowlist drift check"

node --check support/scripts/ui-topology-filter-check.mjs
node --check support/scripts/ui-topology-screenshot-check.mjs
support/scripts/ci/test-protocol-registry-drift.sh
npm --prefix source/ui run test:topology
npm --prefix source/ui run build

echo "[ci] ui topology PASS"
