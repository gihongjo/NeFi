<script>
  import { onMount, onDestroy } from 'svelte';
  import Dashboard from './pages/Dashboard.svelte';
  import Topology from './pages/Topology.svelte';
  import Latency from './pages/Latency.svelte';
  import Settings from './pages/Settings.svelte';
  import { settings, applyTheme } from './lib/settings.svelte.js';
  import { nsFilter } from './lib/ns.svelte.js';
  import { fetchNamespaces } from './api/client.js';

  let page = $state(window.location.pathname);
  let expanded = $state(true);
  let namespaces = $state([]);
  let nsExpanded = $state(true);
  let nsTimer = null;

  async function loadNamespaces() {
    try {
      const data = await fetchNamespaces();
      namespaces = data.namespaces ?? [];
    } catch { /* 연결 안 된 경우 무시 */ }
  }

  onMount(() => {
    applyTheme(settings.themeId);
    const onPop = () => { page = window.location.pathname; };
    window.addEventListener('popstate', onPop);
    loadNamespaces();
    nsTimer = setInterval(loadNamespaces, 30000);
    return () => window.removeEventListener('popstate', onPop);
  });

  onDestroy(() => clearInterval(nsTimer));

  // 테마 변경 시 즉시 적용
  $effect(() => {
    applyTheme(settings.themeId);
  });

  function navigate(path) {
    history.pushState({}, '', path);
    page = path;
  }

  function selectNamespace(ns) {
    nsFilter.active = nsFilter.active === ns ? '' : ns;
    // namespace 클릭 시 현재 페이지가 설정이면 Dashboard로 이동
    if (page === '/settings') navigate('/');
  }

  const navItems = [
    { path: '/',          icon: '☰',  label: 'List'     },
    { path: '/topology',  icon: '⬡',  label: 'Graph'    },
    { path: '/latency',   icon: '◷',  label: 'Latency'  },
  ];
</script>

<div class="app">
  <!-- 사이드바 -->
  <aside class:expanded>
    <div class="logo">
      {#if expanded}
        <span class="logo-text">Nefi</span>
      {:else}
        <span class="logo-icon">N</span>
      {/if}
    </div>

    <nav>
      {#each navItems as item}
        <a
          href={item.path}
          class:active={page === item.path}
          onclick={(e) => { e.preventDefault(); navigate(item.path); }}
          title={!expanded ? item.label : ''}
        >
          <span class="icon">{item.icon}</span>
          {#if expanded}<span class="label">{item.label}</span>{/if}
        </a>
      {/each}
    </nav>

    <!-- Namespace 섹션 -->
    {#if expanded && namespaces.length > 0}
      <div class="ns-section">
        <button class="ns-header" onclick={() => nsExpanded = !nsExpanded}>
          <span class="icon">◈</span>
          <span class="label">Namespace</span>
          <span class="ns-chevron">{nsExpanded ? '▾' : '▸'}</span>
        </button>
        {#if nsExpanded}
          <div class="ns-list">
            <button
              class="ns-item"
              class:ns-active={nsFilter.active === ''}
              onclick={() => { nsFilter.active = ''; }}
            >전체</button>
            {#each namespaces as ns}
              <button
                class="ns-item"
                class:ns-active={nsFilter.active === ns}
                onclick={() => selectNamespace(ns)}
                title={ns}
              >{ns}</button>
            {/each}
          </div>
        {/if}
      </div>
    {:else if !expanded && namespaces.length > 0}
      <div class="ns-icon-hint" title="Namespace 필터 (사이드바 확장 시 표시)">
        <span class="icon">◈</span>
        {#if nsFilter.active}
          <span class="ns-dot"></span>
        {/if}
      </div>
    {/if}

    <!-- 설정 버튼 (토글 바로 위) -->
    <button
      class="settings-btn"
      class:active={page === '/settings'}
      onclick={() => navigate('/settings')}
      title={!expanded ? '설정' : ''}
    >
      <span class="icon">⚙</span>
      {#if expanded}<span class="label">설정</span>{/if}
    </button>

    <button class="toggle" onclick={() => expanded = !expanded} title={expanded ? '사이드바 축소' : '사이드바 확장'}>
      {expanded ? '◀' : '▶'}
    </button>
  </aside>

  <!-- 콘텐츠 -->
  <main>
    {#if page === '/topology'}
      <Topology />
    {:else if page === '/latency'}
      <Latency />
    {:else if page === '/settings'}
      <Settings />
    {:else}
      <Dashboard />
    {/if}
  </main>
</div>

<style>
  :global(*, *::before, *::after) { box-sizing: border-box; margin: 0; padding: 0; }
  :global(body) {
    font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif;
    background: var(--c-bg, #0f1117);
    color: var(--c-text, #e2e8f0);
    height: 100vh;
    overflow: hidden;
  }

  .app {
    display: flex;
    height: 100vh;
  }

  /* ── 사이드바 ── */
  aside {
    display: flex;
    flex-direction: column;
    width: 52px;
    background: var(--c-sidebar, #0a0e17);
    border-right: 1px solid var(--c-border, #1e293b);
    flex-shrink: 0;
    transition: width 0.22s ease;
    overflow: hidden;
  }

  aside.expanded {
    width: 180px;
  }

  .logo {
    height: 52px;
    display: flex;
    align-items: center;
    justify-content: center;
    border-bottom: 1px solid var(--c-border, #1e293b);
    flex-shrink: 0;
  }

  .logo-text {
    font-size: 17px;
    font-weight: 700;
    color: var(--c-accent, #6366f1);
    letter-spacing: 1px;
    white-space: nowrap;
  }

  .logo-icon {
    font-size: 18px;
    font-weight: 700;
    color: var(--c-accent, #6366f1);
  }

  /* ── 네비게이션 ── */
  nav {
    flex: 1;
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding: 12px 8px;
  }

  nav a {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 9px 10px;
    border-radius: 8px;
    text-decoration: none;
    color: var(--c-muted, #64748b);
    font-size: 13px;
    font-weight: 500;
    white-space: nowrap;
    transition: background 0.15s, color 0.15s;
  }

  nav a:hover {
    background: var(--c-surface, #1e293b);
    color: var(--c-text, #e2e8f0);
  }

  nav a.active {
    background: var(--c-accent-bg, #1e1b4b);
    color: var(--c-accent-text, #a5b4fc);
  }

  nav a .icon, .settings-btn .icon {
    font-size: 15px;
    flex-shrink: 0;
    width: 20px;
    text-align: center;
  }

  nav a .label, .settings-btn .label {
    overflow: hidden;
  }

  /* ── 설정 버튼 ── */
  .settings-btn {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 9px 10px;
    margin: 0 8px 4px;
    border-radius: 8px;
    border: none;
    background: transparent;
    color: var(--c-muted, #64748b);
    font-size: 13px;
    font-weight: 500;
    white-space: nowrap;
    cursor: pointer;
    transition: background 0.15s, color 0.15s;
    width: calc(100% - 16px);
    text-align: left;
  }

  .settings-btn:hover {
    background: var(--c-surface, #1e293b);
    color: var(--c-text, #e2e8f0);
  }

  .settings-btn.active {
    background: var(--c-accent-bg, #1e1b4b);
    color: var(--c-accent-text, #a5b4fc);
  }

  /* ── Namespace 섹션 ── */
  .ns-section {
    border-top: 1px solid var(--c-border, #1e293b);
    padding: 8px 0 4px;
    flex-shrink: 0;
  }

  .ns-header {
    display: flex;
    align-items: center;
    gap: 10px;
    width: 100%;
    padding: 6px 10px;
    margin: 0 8px;
    width: calc(100% - 16px);
    border: none;
    background: transparent;
    color: var(--c-muted, #64748b);
    font-size: 12px;
    font-weight: 600;
    cursor: pointer;
    text-align: left;
    border-radius: 6px;
    letter-spacing: 0.05em;
    text-transform: uppercase;
  }
  .ns-header:hover { background: var(--c-surface, #1e293b); color: var(--c-text, #e2e8f0); }

  .ns-chevron { margin-left: auto; font-size: 10px; }

  .ns-list {
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 4px 8px;
    max-height: 240px;
    overflow-y: auto;
  }

  .ns-item {
    display: block;
    width: 100%;
    padding: 5px 10px;
    border: none;
    border-radius: 6px;
    background: transparent;
    color: var(--c-muted, #64748b);
    font-size: 12px;
    cursor: pointer;
    text-align: left;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    transition: background 0.12s, color 0.12s;
  }
  .ns-item:hover { background: var(--c-surface, #1e293b); color: var(--c-text, #e2e8f0); }
  .ns-item.ns-active { background: var(--c-accent-bg, #1e1b4b); color: var(--c-accent-text, #a5b4fc); }

  .ns-icon-hint {
    position: relative;
    display: flex;
    justify-content: center;
    padding: 8px 0;
    color: var(--c-muted, #64748b);
    border-top: 1px solid var(--c-border, #1e293b);
  }

  .ns-dot {
    position: absolute;
    top: 6px;
    right: 10px;
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: var(--c-accent-text, #a5b4fc);
  }

  /* ── 토글 버튼 ── */
  .toggle {
    height: 40px;
    border: none;
    border-top: 1px solid var(--c-border, #1e293b);
    background: transparent;
    color: var(--c-muted, #475569);
    cursor: pointer;
    font-size: 11px;
    flex-shrink: 0;
    transition: color 0.15s, background 0.15s;
    width: 100%;
  }

  .toggle:hover {
    background: var(--c-surface, #1e293b);
    color: var(--c-text, #e2e8f0);
  }

  /* ── 메인 콘텐츠 ── */
  main {
    flex: 1;
    overflow: hidden;
    min-width: 0;
    background: var(--c-bg, #0f1117);
  }
</style>
