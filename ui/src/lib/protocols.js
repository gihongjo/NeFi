const PROTOCOLS = {
  http: { label: 'HTTP', color: '#dcfce7', bg: '#15803d' },
  grpc: { label: 'GRPC', color: '#dbeafe', bg: '#1d4ed8' },
  dns: { label: 'DNS', color: '#ccfbf1', bg: '#0f766e' },
  redis: { label: 'REDIS', color: '#fee2e2', bg: '#b91c1c' },
  postgresql: { label: 'SQL', color: '#ede9fe', bg: '#6d28d9' },
  mysql: { label: 'SQL', color: '#ede9fe', bg: '#6d28d9' },
  kafka: { label: 'KAFKA', color: '#fef3c7', bg: '#b45309' },
  amqp: { label: 'AMQP', color: '#ffedd5', bg: '#c2410c' },
  nats: { label: 'NATS', color: '#e0f2fe', bg: '#0369a1' },
  mongodb: { label: 'MONGO', color: '#dcfce7', bg: '#166534' },
  cassandra: { label: 'CQL', color: '#fce7f3', bg: '#be185d' },
  tcp: { label: 'TCP', color: '#e2e8f0', bg: '#475569' },
};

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

function normalizeProtocol(protocol) {
  return String(protocol || '').trim().toLowerCase();
}

export function protocolDisplayLabel(protocol) {
  const normalized = normalizeProtocol(protocol);
  if (!normalized) return '';
  return PROTOCOLS[normalized]?.label || normalized.toUpperCase();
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
