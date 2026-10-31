import assert from 'node:assert/strict';

import {
  buildTopologyGraph,
  edgeMethodCountText,
  edgePanelDisplay,
  edgeTooltipDisplay,
  latencyEdgeCanFetchDetail,
  latencyEdgeMatchesProtocolFilter,
} from '../../source/ui/src/lib/topologyGraph.js';
import {
  SEMANTIC_ATTRIBUTE_VALUE_LIMIT,
  SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT,
  protocolAttributesText,
  protocolFilterOptions,
  protocolHasSummaryLabels,
  protocolSelectionAllowsSemanticLatency,
  protocolSelectionMatches,
  protocolStatusCountsText,
  protocolSummaryLabels,
} from '../../source/ui/src/lib/protocols.js';

const data = {
  nodes: [
    { id: 'nefi-demo/client', namespace: 'nefi-demo', display_name: 'client', type: 'workload', workload_kind: 'Deployment' },
    { id: 'nefi-demo/server', namespace: 'nefi-demo', display_name: 'server', type: 'workload' },
    { id: 'nefi-demo/idle', namespace: 'nefi-demo', display_name: 'idle', type: 'workload' },
    { id: 'service/nefi-demo/server', namespace: 'nefi-demo', display_name: 'server', type: 'service' },
    { id: 'other/client', namespace: 'other', display_name: 'client', type: 'workload' },
    { id: 'other/server', namespace: 'other', display_name: 'server', type: 'workload' },
  ],
  edges: [
    {
      id: 'nefi-demo/client->nefi-demo/server',
      source: 'nefi-demo/client',
      target: 'nefi-demo/server',
      source_type: 'workload',
      target_type: 'workload',
      kind: 'traffic_metric',
      observed_by: 'both',
      observation_sources: ['metrics', 'conn_hint'],
      protocols: ['http', 'tcp'],
      has_semantic_metrics: true,
      semantic_count: 12,
      tcp_hint_count: 1,
      method_count: 2,
      method_key_limit: SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT,
      method_keys_truncated: true,
      total: 12,
      success_rate: 100,
    },
    {
      id: 'nefi-demo/client->10.0.0.15',
      source: 'nefi-demo/client',
      target: '10.0.0.15',
      source_type: 'workload',
      target_type: 'external_ip',
      kind: 'tcp_hint',
      observed_by: 'conn_hint',
      observation_sources: ['conn_hint'],
      protocols: ['tcp'],
      observed_only: true,
      has_semantic_metrics: false,
      semantic_count: 0,
      tcp_hint_count: 1,
      method_count: 0,
      total: 0,
    },
    {
      id: 'service/nefi-demo/server->nefi-demo/server',
      source: 'service/nefi-demo/server',
      target: 'nefi-demo/server',
      source_type: 'service',
      target_type: 'workload',
      kind: 'service_backend',
      observed_by: 'service_backend',
      observation_sources: ['service_backend'],
      observed_only: true,
      has_semantic_metrics: false,
      semantic_count: 0,
      tcp_hint_count: 0,
      method_count: 0,
      total: 0,
    },
    {
      id: 'other/client->other/server',
      source: 'other/client',
      target: 'other/server',
      source_type: 'workload',
      target_type: 'workload',
      kind: 'traffic_metric',
      observed_by: 'metrics',
      observation_sources: ['metrics'],
      protocols: ['grpc'],
      has_semantic_metrics: true,
      semantic_count: 5,
      method_count: 1,
      total: 5,
      success_rate: 100,
    },
  ],
};

function ids(graph, isEdge) {
  return graph.elements
    .filter(el => (isEdge ? !!el.data.source : !el.data.source))
    .map(el => el.data.id)
    .sort();
}

function edge(graph, id) {
  return graph.elements.find(el => el.data.id === id && el.data.source)?.data;
}

function graph(options) {
  return buildTopologyGraph(data, options);
}

const all = graph();
assert.equal(all.summary.edges, 4);
assert.equal(all.summary.trafficMetricEdges, 2);
assert.equal(all.summary.tcpHintEdges, 1);
assert.equal(all.summary.tcpOnlyEdges, 1);
assert.equal(all.summary.serviceBackendEdges, 1);
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').label, 'HTTP');
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').color, '#4ade80');
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').label_bg, '#15803d');
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').metric_state, 'semantic_metric');
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').has_metric_details, true);
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').method_key_limit, SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT);
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').method_keys_truncated, true);
assert.equal(edgeMethodCountText(edge(all, 'nefi-demo/client->nefi-demo/server')), `2/${SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT}+`);
const semanticDisplay = edgePanelDisplay(edge(all, 'nefi-demo/client->nefi-demo/server'));
assert.equal(semanticDisplay.canFetchLatency, true);
assert.equal(semanticDisplay.showTrafficCounters, true);
assert.equal(semanticDisplay.showMethodCount, true);
assert.equal(semanticDisplay.showTCPHintCount, true);
const semanticTooltip = edgeTooltipDisplay(edge(all, 'nefi-demo/client->nefi-demo/server'));
assert.equal(semanticTooltip.metricState, 'semantic_metric');
assert.equal(semanticTooltip.showProtocol, true);
assert.equal(semanticTooltip.showTrafficCounters, true);
assert.equal(semanticTooltip.showCounts, true);
assert.equal(semanticTooltip.showMetricAbsent, false);
assert.equal(semanticTooltip.showMethodTruncation, true);
assert.equal(edge(all, 'nefi-demo/client->10.0.0.15').label, 'TCP');
assert.equal(edge(all, 'nefi-demo/client->10.0.0.15').color, '#94a3b8');
assert.equal(edge(all, 'nefi-demo/client->10.0.0.15').metric_state, 'tcp_only');
assert.equal(edge(all, 'nefi-demo/client->10.0.0.15').has_metric_details, false);
const tcpDisplay = edgePanelDisplay(edge(all, 'nefi-demo/client->10.0.0.15'));
assert.equal(tcpDisplay.canFetchLatency, false);
assert.equal(tcpDisplay.showTrafficCounters, false);
assert.equal(tcpDisplay.showMethodCount, false);
assert.equal(tcpDisplay.showTCPHintCount, true);
const tcpTooltip = edgeTooltipDisplay(edge(all, 'nefi-demo/client->10.0.0.15'));
assert.equal(tcpTooltip.metricState, 'tcp_only');
assert.equal(tcpTooltip.meaning, 'TCP connection only');
assert.equal(tcpTooltip.showProtocol, true);
assert.equal(tcpTooltip.showTrafficCounters, false);
assert.equal(tcpTooltip.showCounts, false);
assert.equal(tcpTooltip.showTCPHintCount, true);
assert.equal(tcpTooltip.showMetricAbsent, true);
assert.equal(tcpTooltip.showMethodTruncation, false);
assert.equal(edge(all, 'service/nefi-demo/server->nefi-demo/server').label, 'BACKEND');
assert.equal(edge(all, 'service/nefi-demo/server->nefi-demo/server').color, '#f59e0b');
assert.equal(edge(all, 'service/nefi-demo/server->nefi-demo/server').label_bg, '#92400e');
assert.equal(edge(all, 'service/nefi-demo/server->nefi-demo/server').metric_state, 'metadata_only');
assert.equal(edge(all, 'service/nefi-demo/server->nefi-demo/server').has_metric_details, false);
const backendDisplay = edgePanelDisplay(edge(all, 'service/nefi-demo/server->nefi-demo/server'));
assert.equal(backendDisplay.canFetchLatency, false);
assert.equal(backendDisplay.showTrafficCounters, false);
assert.equal(backendDisplay.showSemanticCount, false);
assert.equal(backendDisplay.showMethodCount, false);
assert.equal(backendDisplay.showTCPHintCount, false);
assert.equal(backendDisplay.showRelation, true);
const backendTooltip = edgeTooltipDisplay(edge(all, 'service/nefi-demo/server->nefi-demo/server'));
assert.equal(backendTooltip.metricState, 'metadata_only');
assert.equal(backendTooltip.meaning, 'Service backend metadata');
assert.equal(backendTooltip.showProtocol, false);
assert.equal(backendTooltip.showTrafficCounters, false);
assert.equal(backendTooltip.showCounts, false);
assert.equal(backendTooltip.showTCPHintCount, false);
assert.equal(backendTooltip.showMetricAbsent, true);
assert.equal(backendTooltip.showMethodTruncation, false);
const httpTcpEdge = edge(all, 'nefi-demo/client->nefi-demo/server');
const tcpOnlyEdge = edge(all, 'nefi-demo/client->10.0.0.15');
const serviceBackendEdge = edge(all, 'service/nefi-demo/server->nefi-demo/server');
assert.equal(latencyEdgeMatchesProtocolFilter(httpTcpEdge, []), true);
assert.equal(latencyEdgeMatchesProtocolFilter(tcpOnlyEdge, []), false);
assert.equal(latencyEdgeMatchesProtocolFilter(serviceBackendEdge, []), false);
assert.equal(latencyEdgeMatchesProtocolFilter(httpTcpEdge, ['http']), true);
assert.equal(latencyEdgeMatchesProtocolFilter(httpTcpEdge, ['tcp']), true);
assert.equal(latencyEdgeMatchesProtocolFilter(tcpOnlyEdge, ['tcp']), true);
assert.equal(latencyEdgeMatchesProtocolFilter(serviceBackendEdge, ['tcp']), false);
assert.equal(latencyEdgeCanFetchDetail(httpTcpEdge, []), true);
assert.equal(latencyEdgeCanFetchDetail(httpTcpEdge, ['http']), true);
assert.equal(latencyEdgeCanFetchDetail(httpTcpEdge, ['http', 'tcp']), true);
assert.equal(latencyEdgeCanFetchDetail(httpTcpEdge, ['tcp']), false);
assert.equal(latencyEdgeCanFetchDetail(tcpOnlyEdge, ['tcp']), false);
const clientNode = all.elements.find(el => el.data.id === 'nefi-demo/client' && !el.data.source)?.data;
assert.equal(clientNode?.workload_kind, 'Deployment');

const legacyServiceBackendGraph = buildTopologyGraph({
  nodes: [
    { id: 'service/nefi-demo/legacy', namespace: 'nefi-demo', display_name: 'legacy', type: 'service' },
    { id: 'nefi-demo/legacy', namespace: 'nefi-demo', display_name: 'legacy', type: 'workload' },
  ],
  edges: [
    {
      id: 'service/nefi-demo/legacy->nefi-demo/legacy',
      source: 'service/nefi-demo/legacy',
      target: 'nefi-demo/legacy',
      source_type: 'service',
      target_type: 'workload',
      observed_by: 'service_backend',
      observation_sources: ['service_backend'],
      total: 0,
      success_rate: 0,
    },
  ],
});
const legacyBackend = edge(legacyServiceBackendGraph, 'service/nefi-demo/legacy->nefi-demo/legacy');
assert.equal(legacyServiceBackendGraph.summary.serviceBackendEdges, 1);
assert.equal(legacyBackend.label, 'BACKEND');
assert.equal(legacyBackend.metric_state, 'metadata_only');
assert.equal(legacyBackend.has_metric_details, false);
assert.equal(edgePanelDisplay(legacyBackend).showRelation, true);
assert.equal(edgePanelDisplay(legacyBackend).showTrafficCounters, false);
assert.equal(edgeTooltipDisplay(legacyBackend).showMetricAbsent, true);

const futureProtocolGraph = buildTopologyGraph({
  nodes: [
    { id: 'nefi-demo/client', namespace: 'nefi-demo', display_name: 'client', type: 'workload' },
    { id: 'kube-system/coredns', namespace: 'kube-system', display_name: 'coredns', type: 'workload' },
    { id: 'nefi-demo/db-client', namespace: 'nefi-demo', display_name: 'db-client', type: 'workload' },
    { id: 'nefi-demo/postgres', namespace: 'nefi-demo', display_name: 'postgres', type: 'workload' },
  ],
  edges: [
    {
      id: 'nefi-demo/client->kube-system/coredns',
      source: 'nefi-demo/client',
      target: 'kube-system/coredns',
      source_type: 'workload',
      target_type: 'workload',
      kind: 'traffic_metric',
      observed_by: 'metrics',
      protocols: ['dns'],
      has_semantic_metrics: true,
      semantic_count: 3,
      method_count: 1,
      total: 3,
      success_rate: 100,
    },
    {
      id: 'nefi-demo/db-client->nefi-demo/postgres',
      source: 'nefi-demo/db-client',
      target: 'nefi-demo/postgres',
      source_type: 'workload',
      target_type: 'workload',
      kind: 'traffic_metric',
      observed_by: 'both',
      protocols: ['postgresql', 'tcp'],
      has_semantic_metrics: true,
      semantic_count: 5,
      tcp_hint_count: 1,
      method_count: 2,
      total: 5,
      success_rate: 100,
    },
  ],
});
assert.equal(edge(futureProtocolGraph, 'nefi-demo/client->kube-system/coredns').label, 'DNS');
assert.equal(edge(futureProtocolGraph, 'nefi-demo/client->kube-system/coredns').label_bg, '#0f766e');
assert.equal(edge(futureProtocolGraph, 'nefi-demo/db-client->nefi-demo/postgres').label, 'SQL');
assert.equal(edge(futureProtocolGraph, 'nefi-demo/db-client->nefi-demo/postgres').label_bg, '#6d28d9');
assert.equal(latencyEdgeMatchesProtocolFilter(edge(futureProtocolGraph, 'nefi-demo/db-client->nefi-demo/postgres'), ['tcp', 'postgresql']), true);
assert.equal(latencyEdgeCanFetchDetail(edge(futureProtocolGraph, 'nefi-demo/db-client->nefi-demo/postgres'), ['tcp', 'postgresql']), true);

const protocolCases = [
  ['http', 'HTTP', '#15803d'],
  ['grpc', 'GRPC', '#1d4ed8'],
  ['dns', 'DNS', '#0f766e'],
  ['redis', 'REDIS', '#b91c1c'],
  ['postgresql', 'SQL', '#6d28d9'],
  ['mysql', 'SQL', '#6d28d9'],
  ['kafka', 'KAFKA', '#b45309'],
  ['amqp', 'AMQP', '#c2410c'],
  ['nats', 'NATS', '#0369a1'],
  ['mongodb', 'MONGO', '#166534'],
  ['cassandra', 'CQL', '#be185d'],
];
const protocolGraph = buildTopologyGraph({
  nodes: [
    { id: 'nefi-demo/probe', namespace: 'nefi-demo', display_name: 'probe', type: 'workload' },
    ...protocolCases.map(([protocol]) => ({
      id: `nefi-demo/${protocol}`,
      namespace: 'nefi-demo',
      display_name: protocol,
      type: 'workload',
    })),
  ],
  edges: protocolCases.map(([protocol]) => ({
    id: `nefi-demo/probe->nefi-demo/${protocol}`,
    source: 'nefi-demo/probe',
    target: `nefi-demo/${protocol}`,
    source_type: 'workload',
    target_type: 'workload',
    kind: 'traffic_metric',
    observed_by: 'metrics',
    protocols: [protocol],
    has_semantic_metrics: true,
    semantic_count: 1,
    method_count: 1,
    total: 1,
    success_rate: 100,
  })),
});
for (const [protocol, label, bg] of protocolCases) {
  const got = edge(protocolGraph, `nefi-demo/probe->nefi-demo/${protocol}`);
  assert.equal(got.label, label, protocol);
  assert.equal(got.label_bg, bg, protocol);
  assert.equal(got.metric_state, 'semantic_metric', protocol);
  assert.equal(got.has_metric_details, true, protocol);
}
assert.equal(protocolSummaryLabels(['http']).section, 'Method / Path');
assert.equal(protocolSummaryLabels(['dns']).section, 'Query / Name');
assert.equal(protocolSummaryLabels(['redis']).countTitle, 'Commands');
assert.equal(protocolSummaryLabels(['postgresql', 'tcp']).section, 'Operation / Fingerprint');
assert.equal(protocolSummaryLabels(['kafka']).section, 'API / Topic');
assert.equal(protocolSummaryLabels(['amqp']).section, 'Action / Exchange');
assert.equal(protocolSummaryLabels(['nats']).section, 'Action / Subject');
assert.equal(protocolSummaryLabels(['mongodb']).count, 'commands');
assert.equal(protocolSummaryLabels(['cassandra', 'tcp']).cap, 'CQL operation/resource 상세 일부가 cap으로 생략됐습니다.');
assert.equal(protocolSummaryLabels(['http', 'grpc']).section, 'Method / Path');
assert.equal(protocolSummaryLabels(['postgresql', 'mysql']).section, 'Operation / Fingerprint');
assert.equal(protocolSummaryLabels(['http', 'redis']).section, 'Operation / Resource');
assert.equal(protocolSummaryLabels(['dns', 'kafka', 'tcp']).cap, 'protocol operation/resource 상세 일부가 cap으로 생략됐습니다.');
for (const protocol of ['http', 'grpc', 'dns', 'redis', 'postgresql', 'mysql', 'kafka', 'amqp', 'nats', 'mongodb', 'cassandra']) {
  assert.equal(protocolHasSummaryLabels(protocol), true);
}
assert.equal(protocolHasSummaryLabels('tcp'), false);

const attributeCases = [
  ['dns', { qtype: 'A', rcode: 'NOERROR', raw_packet: 'secret' }, 'qtype=A · rcode=NOERROR'],
  ['redis', { command: 'GET', key_shape: 'key:*', key_count: '1', key: 'raw-key', status: 'OK', value: 'secret' }, 'command=GET · key_shape=key:* · key_count=1 · status=OK'],
  ['postgresql', { operation: 'SELECT', table: 'orders', status: 'OK', query: 'SELECT secret' }, 'operation=SELECT · table=orders · status=OK'],
  ['mysql', { command: 'COM_QUERY', table: 'orders', status: 'OK', query: 'SELECT secret' }, 'command=COM_QUERY · table=orders · status=OK'],
  ['kafka', { api: 'PRODUCE', direction: 'producer', topic: 'orders', status: 'OK', payload: 'secret', key: 'tenant' }, 'api=PRODUCE · direction=producer · topic=orders · status=OK'],
  ['amqp', { method: 'PUBLISH', direction: 'producer', exchange: 'events', routing_key: 'orders.created', status: 'ACK', status_code: '0', body: 'secret', headers: 'token', channel: '1' }, 'method=PUBLISH · direction=producer · exchange=events · routing_key=orders.created · status=ACK · status_code=0'],
  ['nats', { command: 'REQUEST', direction: 'producer', subject: 'svc.lookup', reply_to: '_INBOX.1', status: 'OK', body: 'secret' }, 'command=REQUEST · direction=producer · subject=svc.lookup · reply_to=_INBOX.1 · status=OK'],
  ['mongodb', { command: 'FIND', database: 'shop', collection: 'orders', status: 'OK', document: 'secret', filter: 'token' }, 'command=FIND · database=shop · collection=orders · status=OK'],
  ['cassandra', { operation: 'SELECT', keyspace: 'shop', table: 'orders', status: 'OK', query: 'SELECT secret' }, 'operation=SELECT · keyspace=shop · table=orders · status=OK'],
];
for (const [protocol, attrs, want] of attributeCases) {
  const got = protocolAttributesText(protocol, attrs);
  assert.equal(got, want, protocol);
  assert.doesNotMatch(got, /secret|token|tenant|payload|body|document|query|headers|filter|channel|raw_packet|raw-key|value/);
}
assert.equal(protocolStatusCountsText('dns', [{ status: 3, count: 2 }], { rcode: 'NXDOMAIN' }), 'NXDOMAIN x2');
assert.equal(protocolStatusCountsText('kafka', [{ status: 3, count: 1 }], { status: 'ERROR_3' }), 'ERROR_3 x1');
assert.equal(protocolStatusCountsText('postgresql', [{ status: 1, count: 1 }], { status: '23505' }), '23505 x1');
assert.equal(protocolStatusCountsText('grpc', [{ status: 14, count: 1 }]), 'UNAVAILABLE x1');
assert.equal(protocolStatusCountsText('redis', [{ status: 0, count: 3 }, { status: 1, count: 1 }], { status: '(multiple)' }), 'OK x3 · ERR x1');
assert.equal(protocolStatusCountsText('kafka', [{ status: 0, count: 1 }, { status: 3, count: 1 }], { status: '(multiple)' }), 'OK x1 · ERROR_3 x1');
const longKafkaTopic = 'orders-'.repeat(40);
assert.equal(
  protocolAttributesText('kafka', { api: 'PRODUCE', topic: longKafkaTopic }),
  `api=PRODUCE · topic=${longKafkaTopic.slice(0, SEMANTIC_ATTRIBUTE_VALUE_LIMIT)}...`,
);
assert.equal(protocolAttributesText('unknown', { token: 'secret' }), '');

const undefinedNamespace = graph({ namespaceFilter: undefined });
assert.equal(undefinedNamespace.summary.edges, all.summary.edges);

const namespaceOnly = graph({ namespaceFilter: 'nefi-demo' });
assert.deepEqual(ids(namespaceOnly, true), [
  'nefi-demo/client->10.0.0.15',
  'nefi-demo/client->nefi-demo/server',
  'service/nefi-demo/server->nefi-demo/server',
]);
assert(ids(namespaceOnly, false).includes('10.0.0.15'));
assert(ids(namespaceOnly, false).includes('nefi-demo/idle'));
assert(!ids(namespaceOnly, false).includes('other/client'));

const connectedOnly = graph({ namespaceFilter: 'nefi-demo', showConnectedOnly: true });
assert(!ids(connectedOnly, false).includes('nefi-demo/idle'));
assert(ids(connectedOnly, false).includes('10.0.0.15'));

const noTrafficMetrics = graph({ namespaceFilter: 'nefi-demo', showTrafficMetrics: false });
assert.deepEqual(ids(noTrafficMetrics, true), [
  'nefi-demo/client->10.0.0.15',
  'service/nefi-demo/server->nefi-demo/server',
]);

const noTcpHints = graph({ namespaceFilter: 'nefi-demo', showTcpHints: false });
assert.deepEqual(ids(noTcpHints, true), [
  'nefi-demo/client->nefi-demo/server',
  'service/nefi-demo/server->nefi-demo/server',
]);

const noServiceBackends = graph({ namespaceFilter: 'nefi-demo', showServiceBackends: false });
assert.deepEqual(ids(noServiceBackends, true), [
  'nefi-demo/client->10.0.0.15',
  'nefi-demo/client->nefi-demo/server',
]);

const httpProtocolOnly = graph({ namespaceFilter: 'nefi-demo', protocolFilter: ['http'] });
assert.deepEqual(ids(httpProtocolOnly, true), ['nefi-demo/client->nefi-demo/server']);

const tcpProtocolOnly = graph({ namespaceFilter: 'nefi-demo', protocolFilter: ['tcp'] });
assert.deepEqual(ids(tcpProtocolOnly, true), [
  'nefi-demo/client->10.0.0.15',
  'nefi-demo/client->nefi-demo/server',
]);

const serviceBackendHiddenByProtocol = graph({ namespaceFilter: 'nefi-demo', protocolFilter: ['http'], showServiceBackends: true });
assert.equal(serviceBackendHiddenByProtocol.summary.serviceBackendEdges, 0);
assert(!ids(serviceBackendHiddenByProtocol, true).includes('service/nefi-demo/server->nefi-demo/server'));

assert.deepEqual(protocolFilterOptions().map(protocol => protocol.id), [
  'http',
  'grpc',
  'dns',
  'redis',
  'postgresql',
  'mysql',
  'kafka',
  'amqp',
  'nats',
  'mongodb',
  'cassandra',
  'tcp',
]);
assert.deepEqual(protocolFilterOptions().map(({ id, label }) => ({ id, label })), [
  { id: 'http', label: 'HTTP' },
  { id: 'grpc', label: 'GRPC' },
  { id: 'dns', label: 'DNS' },
  { id: 'redis', label: 'REDIS' },
  { id: 'postgresql', label: 'PostgreSQL' },
  { id: 'mysql', label: 'MySQL' },
  { id: 'kafka', label: 'KAFKA' },
  { id: 'amqp', label: 'AMQP' },
  { id: 'nats', label: 'NATS' },
  { id: 'mongodb', label: 'MONGO' },
  { id: 'cassandra', label: 'CQL' },
  { id: 'tcp', label: 'TCP' },
]);
assert.equal(protocolSelectionMatches(['redis', 'tcp'], ['redis']), true);
assert.equal(protocolSelectionMatches(['redis', 'tcp'], ['dns']), false);
assert.equal(protocolSelectionMatches(['redis', 'tcp'], []), true);
assert.equal(protocolSelectionMatches(['amqp'], ['amqp']), true);
assert.equal(protocolSelectionMatches(['nats'], ['amqp']), false);
assert.equal(protocolSelectionMatches(['mongodb', 'tcp'], ['cassandra', 'mongodb']), true);
assert.equal(protocolSelectionAllowsSemanticLatency([]), true);
assert.equal(protocolSelectionAllowsSemanticLatency(['http']), true);
assert.equal(protocolSelectionAllowsSemanticLatency(['http', 'tcp']), true);
assert.equal(protocolSelectionAllowsSemanticLatency(['tcp']), false);

const tcpOnlyConnected = graph({
  namespaceFilter: 'nefi-demo',
  showTrafficMetrics: false,
  showTcpHints: true,
  showServiceBackends: false,
  showConnectedOnly: true,
});
assert.deepEqual(ids(tcpOnlyConnected, true), ['nefi-demo/client->10.0.0.15']);
assert.deepEqual(ids(tcpOnlyConnected, false), ['10.0.0.15', 'nefi-demo/client']);

const observationEdge = {
  id: 'demo/client->demo/broker', source: 'demo/client', target: 'demo/broker',
  kind: 'protocol_observation', observed_by: 'both', observed_only: true,
  protocols: ['nats', 'tcp'], has_semantic_metrics: false, total: 0,
  observed_count: 7, observed_protocol_counts: { nats: 7 }, tcp_hint_count: 1,
  observation_summaries: [{ protocol: 'nats', operation: 'PUBLISH', resource: 'subject:orders', count: 7 }],
  observation_summary_limit: 64, observation_summaries_truncated: true,
};
const observationsGraph = buildTopologyGraph({ edges: [observationEdge] });
const observation = edge(observationsGraph, observationEdge.id);
assert.equal(observationsGraph.summary.protocolObservationEdges, 1);
assert.equal(observationsGraph.summary.trafficMetricEdges, 0);
assert.equal(observationsGraph.summary.tcpOnlyEdges, 0);
assert.equal(observation.metric_state, 'protocol_only');
assert.equal(observation.color, '#22d3ee');
assert.equal(observation.observed_count, 7);
assert.equal(observation.observation_summaries[0].operation, 'PUBLISH');
assert.equal(observation.observation_summaries_truncated, true);
assert.equal(edgePanelDisplay(observation).showTrafficCounters, false);
assert.equal(edgePanelDisplay(observation).showObservedCount, true);
assert.equal(edgePanelDisplay(observation).showTCPHintCount, true);
assert.equal(edgeTooltipDisplay(observation).showMetricAbsent, true);
assert.equal(edgeTooltipDisplay(observation).showCounts, false);
for (const selected of [[], ['nats'], ['tcp']]) {
  assert.equal(latencyEdgeMatchesProtocolFilter(observation, selected), false);
  assert.equal(latencyEdgeCanFetchDetail(observation, selected), false);
}
assert.equal(buildTopologyGraph({ edges: [observationEdge] }, { showProtocolObservations: false }).summary.edges, 0);
const mixedObservation = { ...observationEdge, kind: 'traffic_metric', total: 1, has_semantic_metrics: true,
  observed_only: false, protocols: ['http', 'nats', 'tcp'], confirmed_protocols: ['http'] };
assert.equal(latencyEdgeCanFetchDetail(mixedObservation, ['nats']), false);
assert.equal(latencyEdgeCanFetchDetail(mixedObservation, ['http']), true);
assert.equal(latencyEdgeMatchesProtocolFilter(mixedObservation, ['nats']), false);
assert.equal(latencyEdgeCanFetchDetail(mixedObservation, []), true);

console.log('[ui-topology-filter] PASS');
