const PROTOCOLS = {
  http: { label: 'HTTP', color: '#dcfce7', bg: '#15803d' },
  grpc: { label: 'GRPC', color: '#dbeafe', bg: '#1d4ed8' },
  dns: { label: 'DNS', color: '#ccfbf1', bg: '#0f766e' },
  redis: { label: 'REDIS', color: '#fee2e2', bg: '#b91c1c' },
  postgresql: { label: 'SQL', filterLabel: 'PostgreSQL', color: '#ede9fe', bg: '#6d28d9' },
  mysql: { label: 'SQL', filterLabel: 'MySQL', color: '#ede9fe', bg: '#6d28d9' },
  kafka: { label: 'KAFKA', color: '#fef3c7', bg: '#b45309' },
  amqp: { label: 'AMQP', color: '#ffedd5', bg: '#c2410c' },
  nats: { label: 'NATS', color: '#e0f2fe', bg: '#0369a1' },
  mongodb: { label: 'MONGO', color: '#dcfce7', bg: '#166534' },
  cassandra: { label: 'CQL', color: '#fce7f3', bg: '#be185d' },
  tcp: { label: 'TCP', color: '#e2e8f0', bg: '#475569' },
};

export const SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT = 64;
export const SEMANTIC_ATTRIBUTE_VALUE_LIMIT = 96;

const PROTOCOL_PRIORITY = [
  'grpc',
  'http',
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
];

const PROTOCOL_FILTER_ORDER = [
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
];

const SUMMARY_LABELS = {
  http: {
    count: 'methods',
    countTitle: 'Methods',
    section: 'Method / Path',
    truncated: 'high-cardinality path 중 상위 method/path만 표시합니다.',
    cap: 'method/path 상세 일부가 cap으로 생략됐습니다.',
  },
  grpc: {
    count: 'methods',
    countTitle: 'Methods',
    section: 'Method / Path',
    truncated: 'high-cardinality path 중 상위 method/path만 표시합니다.',
    cap: 'method/path 상세 일부가 cap으로 생략됐습니다.',
  },
  dns: {
    count: 'queries',
    countTitle: 'Queries',
    section: 'Query / Name',
    truncated: 'high-cardinality DNS query 중 상위 query/name만 표시합니다.',
    cap: 'DNS query/name 상세 일부가 cap으로 생략됐습니다.',
  },
  redis: {
    count: 'commands',
    countTitle: 'Commands',
    section: 'Command / Key',
    truncated: 'high-cardinality Redis key shape 중 상위 command/key만 표시합니다.',
    cap: 'Redis command/key 상세 일부가 cap으로 생략됐습니다.',
  },
  postgresql: {
    count: 'operations',
    countTitle: 'Operations',
    section: 'Operation / Fingerprint',
    truncated: 'high-cardinality SQL fingerprint 중 상위 operation/resource만 표시합니다.',
    cap: 'SQL operation/resource 상세 일부가 cap으로 생략됐습니다.',
  },
  mysql: {
    count: 'operations',
    countTitle: 'Operations',
    section: 'Operation / Fingerprint',
    truncated: 'high-cardinality SQL fingerprint 중 상위 operation/resource만 표시합니다.',
    cap: 'SQL operation/resource 상세 일부가 cap으로 생략됐습니다.',
  },
  kafka: {
    count: 'operations',
    countTitle: 'Operations',
    section: 'API / Topic',
    truncated: 'high-cardinality Kafka topic 중 상위 API/topic만 표시합니다.',
    cap: 'Kafka API/topic 상세 일부가 cap으로 생략됐습니다.',
  },
  amqp: {
    count: 'operations',
    countTitle: 'Operations',
    section: 'Action / Exchange',
    truncated: 'high-cardinality AMQP route 중 상위 action/resource만 표시합니다.',
    cap: 'AMQP action/resource 상세 일부가 cap으로 생략됐습니다.',
  },
  nats: {
    count: 'operations',
    countTitle: 'Operations',
    section: 'Action / Subject',
    truncated: 'high-cardinality NATS subject 중 상위 action/subject만 표시합니다.',
    cap: 'NATS action/subject 상세 일부가 cap으로 생략됐습니다.',
  },
  mongodb: {
    count: 'commands',
    countTitle: 'Commands',
    section: 'Command / Collection',
    truncated: 'high-cardinality MongoDB collection 중 상위 command/resource만 표시합니다.',
    cap: 'MongoDB command/resource 상세 일부가 cap으로 생략됐습니다.',
  },
  cassandra: {
    count: 'operations',
    countTitle: 'Operations',
    section: 'Operation / Fingerprint',
    truncated: 'high-cardinality CQL fingerprint 중 상위 operation/resource만 표시합니다.',
    cap: 'CQL operation/resource 상세 일부가 cap으로 생략됐습니다.',
  },
};

const DEFAULT_SUMMARY_LABELS = SUMMARY_LABELS.http;

const MIXED_SUMMARY_LABELS = {
  count: 'operations',
  countTitle: 'Operations',
  section: 'Operation / Resource',
  truncated: 'high-cardinality protocol summary 중 상위 operation/resource만 표시합니다.',
  cap: 'protocol operation/resource 상세 일부가 cap으로 생략됐습니다.',
};

const PROTOCOL_ATTRIBUTE_KEYS = {
  dns: ['qtype', 'rcode', 'truncated'],
  redis: ['command', 'key_shape', 'key_count', 'status', 'truncated'],
  postgresql: ['operation', 'command', 'table', 'status', 'truncated'],
  mysql: ['operation', 'command', 'table', 'status', 'truncated'],
  kafka: ['api', 'direction', 'topic', 'status', 'truncated'],
  amqp: ['method', 'direction', 'exchange', 'routing_key', 'status', 'status_code', 'truncated'],
  nats: ['command', 'direction', 'subject', 'reply_to', 'queue', 'status', 'truncated'],
  mongodb: ['command', 'database', 'collection', 'status', 'truncated'],
  cassandra: ['operation', 'keyspace', 'table', 'status', 'truncated'],
};

const GRPC_STATUS_LABELS = {
  0: 'OK',
  1: 'CANCELLED',
  2: 'UNKNOWN',
  3: 'INVALID_ARGUMENT',
  4: 'DEADLINE_EXCEEDED',
  5: 'NOT_FOUND',
  6: 'ALREADY_EXISTS',
  7: 'PERMISSION_DENIED',
  8: 'RESOURCE_EXHAUSTED',
  9: 'FAILED_PRECONDITION',
  10: 'ABORTED',
  11: 'OUT_OF_RANGE',
  12: 'UNIMPLEMENTED',
  13: 'INTERNAL',
  14: 'UNAVAILABLE',
  15: 'DATA_LOSS',
  16: 'UNAUTHENTICATED',
};

const DNS_RCODE_LABELS = {
  0: 'NOERROR',
  1: 'FORMERR',
  2: 'SERVFAIL',
  3: 'NXDOMAIN',
  4: 'NOTIMP',
  5: 'REFUSED',
};

function normalizeProtocol(protocol) {
  return String(protocol || '').trim().toLowerCase();
}

function normalizeProtocolList(protocols) {
  return (Array.isArray(protocols) ? protocols : [protocols])
    .map(normalizeProtocol)
    .filter(Boolean);
}

export function primarySemanticProtocol(protocols) {
  const normalized = normalizeProtocolList(protocols)
    .filter(protocol => protocol !== 'tcp');
  return PROTOCOL_PRIORITY.find(protocol => normalized.includes(protocol) && protocol !== 'tcp') || normalized[0] || '';
}

export function protocolDisplayLabel(protocol) {
  const normalized = normalizeProtocol(protocol);
  if (!normalized) return '';
  return PROTOCOLS[normalized]?.label || normalized.toUpperCase();
}

export function protocolFilterLabel(protocol) {
  const normalized = normalizeProtocol(protocol);
  if (!normalized) return '';
  return PROTOCOLS[normalized]?.filterLabel || protocolDisplayLabel(normalized);
}

export function protocolGraphLabel(protocols) {
  const labels = [];
  for (const protocol of protocols || []) {
    const normalized = normalizeProtocol(protocol);
    if (!normalized || normalized === 'tcp') continue;
    const label = protocolDisplayLabel(normalized);
    if (label && !labels.includes(label)) labels.push(label);
  }
  return labels.join('+');
}

export function protocolLabelStyle(protocols) {
  const normalized = (protocols || []).map(normalizeProtocol).filter(Boolean);
  const selected = PROTOCOL_PRIORITY.find(protocol => normalized.includes(protocol));
  return PROTOCOLS[selected] || { color: '#e2e8f0', bg: '#334155' };
}

export function protocolSummaryLabels(protocols) {
  const summaryProtocols = [
    ...new Set(
      normalizeProtocolList(protocols)
        .filter(protocol => protocol !== 'tcp' && SUMMARY_LABELS[protocol]),
    ),
  ];
  if (summaryProtocols.length > 1) {
    const summaries = summaryProtocols.map(protocol => SUMMARY_LABELS[protocol]);
    const signatures = new Set(summaries.map(summary => [
      summary.count,
      summary.countTitle,
      summary.section,
      summary.truncated,
      summary.cap,
    ].join('\x00')));
    if (signatures.size > 1) return MIXED_SUMMARY_LABELS;
    return summaries[0];
  }
  if (summaryProtocols.length === 1) return SUMMARY_LABELS[summaryProtocols[0]];

  const protocol = primarySemanticProtocol(protocols);
  return SUMMARY_LABELS[protocol] || DEFAULT_SUMMARY_LABELS;
}

export function protocolHasSummaryLabels(protocol) {
  return Boolean(SUMMARY_LABELS[normalizeProtocol(protocol)]);
}

export function protocolAttributeEntries(protocol, attrs) {
  const normalized = normalizeProtocol(protocol);
  const allowedKeys = PROTOCOL_ATTRIBUTE_KEYS[normalized] || [];
  if (!attrs || allowedKeys.length === 0) return [];
  return allowedKeys
    .map(key => {
      const value = String(attrs[key] ?? '').trim();
      if (value.length <= SEMANTIC_ATTRIBUTE_VALUE_LIMIT) return [key, value];
      return [key, `${value.slice(0, SEMANTIC_ATTRIBUTE_VALUE_LIMIT)}...`];
    })
    .filter(([, value]) => value !== '');
}

export function protocolAttributeKeys(protocol) {
  const normalized = normalizeProtocol(protocol);
  return [...(PROTOCOL_ATTRIBUTE_KEYS[normalized] || [])];
}

export function protocolAttributesText(protocol, attrs) {
  return protocolAttributeEntries(protocol, attrs)
    .map(([key, value]) => `${key}=${value}`)
    .join(' · ');
}

function semanticStatusAttribute(protocol, attrs) {
  const normalized = normalizeProtocol(protocol);
  const entries = protocolAttributeEntries(normalized, attrs);
  const byKey = Object.fromEntries(entries);
  if (normalized === 'dns' && byKey.rcode && byKey.rcode !== '(multiple)') return byKey.rcode;
  if (byKey.status && byKey.status !== '(multiple)') return byKey.status;
  if (normalized === 'amqp' && byKey.status_code && byKey.status_code !== '(multiple)') return byKey.status_code;
  return '';
}

export function protocolStatusLabel(protocol, status, attrs = null) {
  const normalized = normalizeProtocol(protocol);
  const semanticStatus = semanticStatusAttribute(normalized, attrs);
  if (semanticStatus) return semanticStatus;

  const value = Number(status);
  if (!Number.isFinite(value)) return String(status ?? '').trim() || 'unknown';

  if (normalized === 'http') return `${value}`;
  if (normalized === 'grpc') return GRPC_STATUS_LABELS[value] || `${value}`;
  if (normalized === 'dns') return DNS_RCODE_LABELS[value] || `RCODE_${value}`;
  if (normalized === 'redis') return value === 0 ? 'OK' : 'ERR';
  if (normalized === 'kafka') return value === 0 ? 'OK' : `ERROR_${value}`;
  if (normalized === 'amqp') {
    if (value === 0) return 'ACK/OK';
    if (value === 1) return 'NACK/ERR';
    return `${value}`;
  }
  if (normalized === 'nats') return value === 0 ? 'OK' : 'ERROR';
  if (normalized === 'postgresql' || normalized === 'mysql' || normalized === 'mongodb' || normalized === 'cassandra') {
    return value === 0 ? 'OK' : `${value}`;
  }
  return value === 0 ? 'OK' : `${value}`;
}

export function protocolStatusCounts(protocol, counts, attrs = null) {
  if (!Array.isArray(counts)) return [];
  const useSemanticStatus = counts.length === 1 ? attrs : null;
  return counts
    .map(item => ({
      status: item?.status,
      label: protocolStatusLabel(protocol, item?.status, useSemanticStatus),
      count: Number(item?.count || 0),
    }))
    .filter(item => item.count > 0);
}

export function protocolStatusCountsText(protocol, counts, attrs = null) {
  const items = protocolStatusCounts(protocol, counts, attrs);
  if (items.length === 0) return '—';
  return items.map(item => `${item.label} x${item.count}`).join(' · ');
}

export function protocolSelectionMatches(protocols, selectedProtocols) {
  const selected = normalizeProtocolList(selectedProtocols);
  if (selected.length === 0) return true;
  const observed = new Set(normalizeProtocolList(protocols));
  return selected.some(protocol => observed.has(protocol));
}

export function protocolSelectionAllowsSemanticLatency(selectedProtocols) {
  const selected = normalizeProtocolList(selectedProtocols);
  return selected.length === 0 || selected.some(protocol => protocol !== 'tcp');
}

export function protocolFilterOptions() {
  return PROTOCOL_FILTER_ORDER.map(protocol => ({
    id: protocol,
    label: protocolFilterLabel(protocol),
  }));
}
