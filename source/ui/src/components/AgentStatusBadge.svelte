<script>
  import { onMount, onDestroy } from 'svelte';
  import { fetchAgents } from '../api/client.js';

  let loaded = $state(false);
  let connected = $state(0);
  let total = $state(0);
  let agents = $state([]);
  let server = $state(null);
  let pollTimer = null;

  async function load() {
    try {
      const data = await fetchAgents();
      connected = data.connected ?? 0;
      total = data.total ?? 0;
      agents = data.agents ?? [];
      server = data.server ?? null;
      loaded = true;
    } catch {
      loaded = true;
      connected = 0;
      total = 0;
      agents = [];
      server = null;
    }
  }

  function hasProblems() {
    if (!loaded) return false;
    if (total === 0 || connected < total) return true;
    if ((server?.store_subscriber_drops || 0) > 0 || (server?.hub_client_drops || 0) > 0) return true;
    return agents.some(a => {
      const t = a.telemetry;
      return (t?.events_dropped || 0) > 0
        || (t?.conn_hints_dropped || 0) > 0
        || (t?.telemetry_dropped || 0) > 0
        || bpfReserveFailed(t) > 0
        || (t?.grpc_uprobe_failed || 0) > 0
        || !!t?.bpf_stats_last_error
        || !!t?.resolver_last_error;
    });
  }

  function bpfSubmitted(t) {
    return (t?.bpf_main_events_submitted || 0)
      + (t?.bpf_grpc_events_submitted || 0)
      + (t?.bpf_ssl_events_submitted || 0);
  }

  function bpfReserveFailed(t) {
    return (t?.bpf_main_ringbuf_reserve_failed || 0)
      + (t?.bpf_grpc_ringbuf_reserve_failed || 0)
      + (t?.bpf_ssl_ringbuf_reserve_failed || 0);
  }

  function grpcFailureReasonText(t) {
    const reasons = t?.grpc_uprobe_failure_reasons || {};
    const parts = Object.keys(reasons)
      .sort()
      .map(k => `${k}:${reasons[k]}`);
    return parts.length ? ` reasons=${parts.join(',')}` : '';
  }

  function grpcTargetText(t) {
    const targets = t?.grpc_uprobe_targets || [];
    if (!targets.length) return '';
    const values = targets.map(target => {
      const reason = target.reason ? `/${target.reason}` : '';
      return `${target.target || 'unknown'}:${target.status || 'unknown'}${reason}`;
    });
    const suffix = t?.grpc_uprobe_targets_truncated ? ',...' : '';
    return ` targets=${values.join(',')}${suffix}`;
  }

  function titleText() {
    if (!loaded) return 'Agent 상태 확인 중';
    if (agents.length === 0) return '연결된 agent 없음';
    const lines = agents.map(a => {
      const t = a.telemetry;
      const base = `${a.connected ? 'connected' : 'disconnected'} ${a.node_name || a.peer_addr || a.id}`;
      if (!t) return `${base} (${a.received || 0} received)`;
      const resolver = t.resolver_last_error ? ` resolver_error=${t.resolver_last_error}` : '';
      const bpfError = t.bpf_stats_last_error ? ` bpf_error=${t.bpf_stats_last_error}` : '';
      const bpfByLoader = `main=${t.bpf_main_events_submitted || 0}/${t.bpf_main_ringbuf_reserve_failed || 0} grpc=${t.bpf_grpc_events_submitted || 0}/${t.bpf_grpc_ringbuf_reserve_failed || 0} ssl=${t.bpf_ssl_events_submitted || 0}/${t.bpf_ssl_ringbuf_reserve_failed || 0}`;
      const grpcAttach = `grpc_attach=${t.grpc_uprobe_attached || 0}/${t.grpc_uprobe_failed || 0}/${t.grpc_uprobe_retry_pending || 0}`;
      return `${base} read=${t.events_read || 0} sent=${t.events_sent || 0} user_drop=${t.events_dropped || 0} hints=${t.conn_hints_sent || 0}/${t.conn_hints_dropped || 0} bpf=${bpfSubmitted(t)}/${bpfReserveFailed(t)} (${bpfByLoader}) ${grpcAttach}${grpcFailureReasonText(t)}${grpcTargetText(t)}${resolver}${bpfError}`;
    });
    if (server) {
      lines.push(`server store_drops=${server.store_subscriber_drops || 0} hub_drops=${server.hub_client_drops || 0}`);
    }
    return lines.join('\n');
  }

  onMount(() => {
    load();
    pollTimer = setInterval(load, 5000);
  });

  onDestroy(() => clearInterval(pollTimer));
</script>

<div
  class="agent-badge"
  class:healthy={loaded && !hasProblems()}
  class:degraded={loaded && hasProblems()}
  title={titleText()}
>
  Agents {loaded ? `${connected}/${total}` : '...'}
</div>

<style>
  .agent-badge {
    font-size: 12px;
    padding: 4px 10px;
    border-radius: 99px;
    font-weight: 500;
    background: #1e293b;
    color: #94a3b8;
    align-self: flex-end;
    margin-bottom: 2px;
    white-space: nowrap;
  }
  .agent-badge.healthy {
    background: #14532d;
    color: #4ade80;
  }
  .agent-badge.degraded {
    background: #450a0a;
    color: #f87171;
  }
</style>
