const base = () => `${window.location.protocol}//${window.location.host}`;

export async function fetchStats(windowSec) {
  const r = await fetch(`${base()}/api/v1/stats?window=${windowSec}`);
  if (!r.ok) throw new Error(`stats ${r.status}`);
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

export async function fetchNamespaces() {
  const r = await fetch(`${base()}/api/v1/namespaces`);
  if (!r.ok) throw new Error(`namespaces ${r.status}`);
  return r.json();
}
