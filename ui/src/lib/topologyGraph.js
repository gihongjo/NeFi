import {
  protocolGraphLabel,
  protocolLabelStyle,
  protocolSelectionAllowsSemanticLatency,
  protocolSelectionMatches,
} from './protocols.js';

export function edgeObservedBy(edge) {
  return edge?.observed_by || ((edge?.total || 0) === 0 ? 'conn_hint' : 'metrics');
}

export function edgeObservedOnly(edge) {
  if (typeof edge?.observed_only === 'boolean') return edge.observed_only;
  return edgeObservedBy(edge) === 'conn_hint' && (edge?.total || 0) === 0;
}

export function edgeKind(edge) {
  if (edge?.kind) return edge.kind;
  const observedBy = edgeObservedBy(edge);
  const sources = Array.isArray(edge?.observation_sources) ? edge.observation_sources : [];
  if (observedBy === 'service_backend' || sources.includes('service_backend')) return 'service_backend';
  if ((edge?.total || 0) === 0 && (edge?.observed_count || 0) > 0) return 'protocol_observation';
  if (observedBy === 'conn_hint') return 'tcp_hint';
  return 'traffic_metric';
}

export function edgeProtocols(edge) {
  if (Array.isArray(edge?.protocols) && edge.protocols.length > 0) return edge.protocols;
  if (edgeKind(edge || {}) === 'tcp_hint') return ['tcp'];
  return [];
}

export function rateColor(rate) {
  if (rate == null) return '#94a3b8';
  if (rate >= 95) return '#4ade80';
  if (rate >= 80) return '#facc15';
  return '#f87171';
}

export function edgeColor(edge, observedOnly, kind = edgeKind(edge)) {
  if (kind === 'service_backend') return '#f59e0b';
  if (kind === 'protocol_observation') return '#22d3ee';
  return observedOnly ? '#94a3b8' : rateColor(edge?.success_rate);
}

export function edgeGraphLabel(edge) {
  const kind = edgeKind(edge || {});
  if (kind === 'service_backend') return 'BACKEND';
  if (kind === 'tcp_hint') return 'TCP';
  const label = protocolGraphLabel(edgeProtocols(edge || {}));
  if (label) return label;
  return 'METRIC';
}

export function edgeLabelStyle(edge) {
  const kind = edgeKind(edge || {});
  if (kind === 'service_backend') return { color: '#fef3c7', bg: '#92400e' };
  if (kind === 'tcp_hint') return { color: '#e2e8f0', bg: '#475569' };
  return protocolLabelStyle(edgeProtocols(edge || {}));
}

export function edgeMetricState(edge) {
  const kind = edgeKind(edge || {});
  if (kind === 'service_backend') return 'metadata_only';
  if (kind === 'protocol_observation') return 'protocol_only';
  if (kind === 'tcp_hint' || edgeObservedOnly(edge)) return 'tcp_only';
  return 'semantic_metric';
}

export function edgeHasMetricDetails(edge) {
  return edgeMetricState(edge) === 'semantic_metric' &&
    (!!edge?.has_semantic_metrics || (edge?.total || 0) > 0);
}

function normalizeSelectedProtocols(selectedProtocols) {
  return (Array.isArray(selectedProtocols) ? selectedProtocols : [selectedProtocols])
    .map(protocol => String(protocol || '').trim().toLowerCase())
    .filter(Boolean);
}

export function edgeObservationCount(edge, selectedProtocols = []) {
  const selected = normalizeSelectedProtocols(selectedProtocols);
  if (selected.length === 0) return edge?.observed_count || 0;
  return Object.entries(edge?.observed_protocol_counts || {}).reduce((sum, [protocol, count]) =>
    sum + (protocolSelectionMatches([protocol], selected) ? count : 0), 0);
}

export function edgeObservationSummaries(edge, selectedProtocols = []) {
  return (edge?.observation_summaries || []).filter(summary =>
    protocolSelectionMatches([summary.protocol], selectedProtocols));
}

export function latencyEdgeMatchesProtocolFilter(edge, selectedProtocols = []) {
  const selected = normalizeSelectedProtocols(selectedProtocols);
  if (selected.length === 0) return edgeHasMetricDetails(edge);
  if (!protocolSelectionMatches(edgeProtocols(edge), selected)) return false;
  if (edgeHasMetricDetails(edge)) {
    if (!protocolSelectionAllowsSemanticLatency(selected)) return selected.includes('tcp');
    return latencyEdgeCanFetchDetail(edge, selected);
  }
  return edgeMetricState(edge) === 'tcp_only' && selected.includes('tcp');
}

export function latencyEdgeCanFetchDetail(edge, selectedProtocols = []) {
  return edgeHasMetricDetails(edge) && protocolSelectionAllowsSemanticLatency(selectedProtocols) &&
    protocolSelectionMatches(edge?.confirmed_protocols || edgeProtocols(edge), selectedProtocols);
}

export function edgePanelDisplay(edge) {
  const metricState = edgeMetricState(edge || {});
  const hasTCPHints = (edge?.tcp_hint_count || 0) > 0;
  return {
    metricState,
    canFetchLatency: edgeHasMetricDetails(edge),
    showProtocol: metricState !== 'metadata_only',
    showRelation: metricState === 'metadata_only',
    showTrafficCounters: metricState === 'semantic_metric',
    showSemanticCount: metricState === 'semantic_metric',
    showMethodCount: metricState === 'semantic_metric',
    showObservedCount: (edge?.observed_count || 0) > 0,
    showTCPHintCount: metricState === 'tcp_only' || (metricState !== 'metadata_only' && hasTCPHints),
    showLastSeen: metricState === 'tcp_only' || (metricState !== 'metadata_only' && !!edge?.last_seen),
    showMethodTruncation: metricState === 'semantic_metric' && !!edge?.method_keys_truncated,
  };
}

export function edgeMethodCountText(edge) {
  const count = edge?.method_count || 0;
  if (!edge?.method_keys_truncated) return `${count}`;
  const limit = edge?.method_key_limit || count;
  return `${count}/${limit}+`;
}

export function edgeTooltipDisplay(edge) {
  const metricState = edgeMetricState(edge || {});
  return {
    metricState,
    showProtocol: metricState !== 'metadata_only',
    showTrafficCounters: metricState === 'semantic_metric',
    showCounts: metricState === 'semantic_metric',
    showObservedCount: (edge?.observed_count || 0) > 0,
    showTCPHintCount: metricState === 'tcp_only' || (metricState === 'protocol_only' && (edge?.tcp_hint_count || 0) > 0),
    showMetricAbsent: metricState !== 'semantic_metric',
    showMethodTruncation: metricState === 'semantic_metric' && !!edge?.method_keys_truncated,
    showLastSeen: metricState === 'tcp_only' || (metricState !== 'metadata_only' && !!edge?.last_seen),
    meaning: metricState === 'metadata_only'
      ? 'Service backend metadata'
      : metricState === 'tcp_only'
        ? 'TCP connection only'
        : metricState === 'protocol_only' ? 'Protocol observation; outcome unconfirmed' : '',
  };
}

export function isLoopbackEndpoint(id) {
  return id === '::1' || id === '127.0.0.1' || /^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(id || '');
}

export function inferEndpointType(id) {
  if (id?.startsWith('service/')) return 'service';
  if (id === 'default/kubernetes') return 'service';
  if (id?.startsWith('node/')) return 'node';
  if (isLoopbackEndpoint(id)) return 'loopback';
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(id)) return 'external_ip';
  return 'external';
}

export function fallbackNode(id, endpointType) {
  return {
    id,
    namespace: '',
    workload: id,
    display_name: id,
    type: endpointType || inferEndpointType(id),
    workload_kind: '',
  };
}

export function emptyTopologySummary() {
  return {
    nodes: 0,
    edges: 0,
    trafficMetricEdges: 0,
    protocolObservationEdges: 0,
    tcpHintEdges: 0,
    tcpOnlyEdges: 0,
    serviceBackendEdges: 0,
    hiddenNodes: 0,
  };
}

function shouldShowEdge(edge, options) {
  const kind = edgeKind(edge);
  if (kind === 'service_backend') return options.showServiceBackends;
  if (kind === 'tcp_hint') return options.showTcpHints;
  if (kind === 'protocol_observation') return options.showProtocolObservations;
  return options.showTrafficMetrics;
}

function ensureEndpointNode(nodeMap, allNodeMap, id, endpointType) {
  if (!nodeMap[id]) {
    nodeMap[id] = allNodeMap[id] || fallbackNode(id, endpointType);
  }
}

export function buildTopologyGraph(data, options = {}) {
  const opts = {
    namespaceFilter: '',
    showTrafficMetrics: true,
    showProtocolObservations: true,
    showTcpHints: true,
    showServiceBackends: true,
    showConnectedOnly: false,
    protocolFilter: [],
    ...options,
  };
  const filter = String(opts.namespaceFilter || '').trim().toLowerCase();
  const allNodeMap = {};
  const nodeMap = {};

  (data?.nodes || []).forEach(n => {
    allNodeMap[n.id] = n;
    if (filter && !n.namespace?.toLowerCase().includes(filter)) return;
    nodeMap[n.id] = n;
  });

  const edgeList = [];
  const connectedNodeIds = new Set();
  const summary = emptyTopologySummary();

  (data?.edges || []).forEach(e => {
    if (!shouldShowEdge(e, opts)) return;
    if (!protocolSelectionMatches(edgeProtocols(e), opts.protocolFilter)) return;
    if (filter) {
      const srcOk = !!nodeMap[e.source];
      const dstOk = !!nodeMap[e.target];
      if (!srcOk && !dstOk) return;
    }
    ensureEndpointNode(nodeMap, allNodeMap, e.source, e.source_type);
    ensureEndpointNode(nodeMap, allNodeMap, e.target, e.target_type);
    connectedNodeIds.add(e.source);
    connectedNodeIds.add(e.target);
    edgeList.push(e);

    const kind = edgeKind(e);
    if (kind === 'service_backend') summary.serviceBackendEdges += 1;
    else if (kind === 'protocol_observation') summary.protocolObservationEdges += 1;
    else if (kind === 'tcp_hint') {
      summary.tcpHintEdges += 1;
      summary.tcpOnlyEdges += 1;
    }
    else summary.trafficMetricEdges += 1;
  });

  const nodesBeforePrune = Object.keys(nodeMap).length;
  if (opts.showConnectedOnly) {
    Object.keys(nodeMap).forEach(id => {
      if (!connectedNodeIds.has(id)) delete nodeMap[id];
    });
  }

  const elements = [];
  Object.values(nodeMap).forEach(n => {
    elements.push({
      data: {
        id: n.id,
        label: n.display_name || n.name || n.workload || n.id,
        namespace: n.namespace || '',
        type: n.type || 'workload',
        workload_kind: n.workload_kind || '',
      },
    });
  });

  edgeList.forEach(e => {
    const kind = edgeKind(e);
    const observed_by = edgeObservedBy(e);
    const observed_only = edgeObservedOnly(e);
    const labelStyle = edgeLabelStyle(e);
    elements.push({
      data: {
        id: e.id,
        source: e.source,
        target: e.target,
        total: e.total,
        success: e.success,
        error: e.error,
        success_rate: e.success_rate,
        avg_latency_ms: e.avg_latency_ms || 0,
        source_type: e.source_type || 'workload',
        target_type: e.target_type || 'workload',
        kind,
        observed_by,
        observed_only,
        observation_sources: e.observation_sources || [],
        protocols: edgeProtocols(e),
        confirmed_protocols: e.confirmed_protocols,
        has_semantic_metrics: !!e.has_semantic_metrics,
        metric_state: edgeMetricState(e),
        has_metric_details: edgeHasMetricDetails(e),
        semantic_count: e.semantic_count || 0,
        observed_count: e.observed_count || 0,
        observed_protocol_counts: e.observed_protocol_counts || {},
        observation_summaries: e.observation_summaries || [],
        observation_summary_limit: e.observation_summary_limit || 0,
        observation_summaries_truncated: !!e.observation_summaries_truncated,
        tcp_hint_count: e.tcp_hint_count || 0,
        method_count: e.method_count || 0,
        method_key_limit: e.method_key_limit || 0,
        method_keys_truncated: !!e.method_keys_truncated,
        last_seen: e.last_seen || 0,
        label: edgeGraphLabel(e),
        label_color: labelStyle.color,
        label_bg: labelStyle.bg,
        color: edgeColor(e, observed_only, kind),
      },
    });
  });

  summary.nodes = Object.keys(nodeMap).length;
  summary.edges = edgeList.length;
  summary.hiddenNodes = Math.max(0, nodesBeforePrune - summary.nodes);
  return { elements, summary };
}
