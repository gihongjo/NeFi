<script>
  import { onMount, onDestroy } from 'svelte';
  import { fetchAgents } from '../api/client.js';

  let loaded = $state(false);
  let connected = $state(0);
  let total = $state(0);
  let agents = $state([]);
  let pollTimer = null;

  async function load() {
    try {
      const data = await fetchAgents();
      connected = data.connected ?? 0;
      total = data.total ?? 0;
      agents = data.agents ?? [];
      loaded = true;
    } catch {
      loaded = true;
      connected = 0;
      total = 0;
      agents = [];
    }
  }

  function titleText() {
    if (!loaded) return 'Agent 상태 확인 중';
    if (agents.length === 0) return '연결된 agent 없음';
    return agents
      .map(a => `${a.connected ? 'connected' : 'disconnected'} ${a.node_name || a.peer_addr || a.id} (${a.received || 0} events)`)
      .join('\n');
  }

  onMount(() => {
    load();
    pollTimer = setInterval(load, 5000);
  });

  onDestroy(() => clearInterval(pollTimer));
</script>

<div
  class="agent-badge"
  class:healthy={loaded && total > 0 && connected === total}
  class:degraded={loaded && (total === 0 || connected < total)}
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
