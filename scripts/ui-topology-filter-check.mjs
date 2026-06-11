import assert from 'node:assert/strict';

import { buildTopologyGraph } from '../ui/src/lib/topologyGraph.js';

const data = {
  nodes: [
    { id: 'nefi-demo/client', namespace: 'nefi-demo', display_name: 'client', type: 'workload' },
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
      observed_by: 'metrics',
      observation_sources: ['metrics'],
      protocols: ['http'],
      has_semantic_metrics: true,
      semantic_count: 12,
      tcp_hint_count: 0,
      method_count: 2,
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
assert.equal(all.summary.serviceBackendEdges, 1);
assert.equal(edge(all, 'nefi-demo/client->nefi-demo/server').label, 'HTTP');
assert.equal(edge(all, 'nefi-demo/client->10.0.0.15').label, 'TCP');
assert.equal(edge(all, 'service/nefi-demo/server->nefi-demo/server').label, 'SVC');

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

const tcpOnlyConnected = graph({
  namespaceFilter: 'nefi-demo',
  showTrafficMetrics: false,
  showTcpHints: true,
  showServiceBackends: false,
  showConnectedOnly: true,
});
assert.deepEqual(ids(tcpOnlyConnected, true), ['nefi-demo/client->10.0.0.15']);
assert.deepEqual(ids(tcpOnlyConnected, false), ['10.0.0.15', 'nefi-demo/client']);

console.log('[ui-topology-filter] PASS');
