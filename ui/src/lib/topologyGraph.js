export function edgeObservedBy(edge) {
  return edge?.observed_by || ((edge?.total || 0) === 0 ? 'conn_hint' : 'metrics');
}

export function edgeObservedOnly(edge) {
  if (typeof edge?.observed_only === 'boolean') return edge.observed_only;
  return edgeObservedBy(edge) === 'conn_hint' && (edge?.total || 0) === 0;
}

export function edgeKind(edge) {
  if (edge?.kind) return edge.kind;
  if (edgeObservedBy(edge) === 'conn_hint') return 'tcp_hint';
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
  if (kind === 'service_backend') return '#64748b';
  return observedOnly ? '#94a3b8' : rateColor(edge?.success_rate);
}

export function edgeGraphLabel(edge) {
  const kind = edgeKind(edge || {});
  if (kind === 'service_backend') return 'SVC';
  if (kind === 'tcp_hint') return 'TCP';
  const protocols = edgeProtocols(edge || {}).filter(p => p !== 'tcp').map(p => p.toUpperCase());
  if (protocols.length > 0) return protocols.join('+');
  return 'METRIC';
}

export function edgeLabelStyle(edge) {
  const kind = edgeKind(edge || {});
  if (kind === 'service_backend') return { color: '#cbd5e1', bg: '#334155' };
  if (kind === 'tcp_hint') return { color: '#e2e8f0', bg: '#475569' };
  const protocols = edgeProtocols(edge || {});
  if (protocols.includes('grpc')) return { color: '#dbeafe', bg: '#1d4ed8' };
  if (protocols.includes('http')) return { color: '#dcfce7', bg: '#15803d' };
  return { color: '#e2e8f0', bg: '#334155' };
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
  };
}

export function emptyTopologySummary() {
  return {
    nodes: 0,
    edges: 0,
    trafficMetricEdges: 0,
    tcpHintEdges: 0,
    serviceBackendEdges: 0,
    hiddenNodes: 0,
  };
}

function shouldShowEdge(edge, options) {
  const kind = edgeKind(edge);
  if (kind === 'service_backend') return options.showServiceBackends;
  if (kind === 'tcp_hint') return options.showTcpHints;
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
    showTcpHints: true,
    showServiceBackends: true,
    showConnectedOnly: false,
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
    else if (kind === 'tcp_hint') summary.tcpHintEdges += 1;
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
        has_semantic_metrics: !!e.has_semantic_metrics,
        semantic_count: e.semantic_count || 0,
        tcp_hint_count: e.tcp_hint_count || 0,
        method_count: e.method_count || 0,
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
