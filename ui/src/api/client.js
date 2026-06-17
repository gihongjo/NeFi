const base = () => `${window.location.protocol}//${window.location.host}`;

export async function fetchStats(windowSec) {
  const r = await fetch(`${base()}/api/v1/stats?window=${windowSec}`);
  if (!r.ok) throw new Error(`stats ${r.status}`);
  return r.json();
}

export async function fetchAgents() {
  const r = await fetch(`${base()}/api/v1/agents`);
  if (!r.ok) throw new Error(`agents ${r.status}`);
  return r.json();
}

export async function fetchTopology(limit = 5000, namespace = '') {
  let url = `${base()}/api/v1/topology?limit=${limit}`;
  if (namespace) url += `&namespace=${encodeURIComponent(namespace)}`;
  const r = await fetch(url);
  if (!r.ok) throw new Error(`topology ${r.status}`);
  return r.json();
}

export async function fetchEvents(limit = 100, namespace = '') {
  let url = `${base()}/api/v1/events?limit=${limit}`;
  if (namespace) url += `&namespace=${encodeURIComponent(namespace)}`;
  const r = await fetch(url);
  if (!r.ok) throw new Error(`events ${r.status}`);
  return r.json();
}

export async function fetchEdgeLatency(src, dst, window = 300, protocols = []) {
  const params = new URLSearchParams({
    src,
    dst,
    window: `${window}`,
  });
  for (const protocol of protocols || []) {
    params.append('protocol', protocol);
  }
  const url = `${base()}/api/v1/topology/edge/latency?${params.toString()}`;
  const r = await fetch(url);
  if (!r.ok) throw new Error(`edge-latency ${r.status}`);
  return r.json();
}

export async function fetchNamespaces() {
  const r = await fetch(`${base()}/api/v1/namespaces`);
  if (!r.ok) throw new Error(`namespaces ${r.status}`);
  return r.json();
}
