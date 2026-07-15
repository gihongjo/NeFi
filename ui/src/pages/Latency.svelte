<script>
  import { onMount, onDestroy } from 'svelte';
  import { fetchTopology, fetchEdgeLatency } from '../api/client.js';
  import { nsFilter } from '../lib/ns.svelte.js';
  import {
    protocolAttributesText,
    protocolDisplayLabel,
    protocolFilterOptions,
    protocolStatusCountsText,
    protocolSummaryLabels,
  } from '../lib/protocols.js';
  import {
    edgeMetricState,
    edgeProtocols,
    latencyEdgeCanFetchDetail,
    latencyEdgeMatchesProtocolFilter,
  } from '../lib/topologyGraph.js';

  let allEdges = $state([]);
  let selectedProtocols = $state([]);
  let sortKey = $state('avg_latency_ms');
  let sortDir = $state(-1);
  let pollTimer = null;
  let selected = $state(null);
  let panel = $state({ loading: false, data: null, protocolKey: '' });

  const protocolOptions = protocolFilterOptions();

  let edges = $derived(
    allEdges.filter(edge => latencyEdgeMatchesProtocolFilter(edge, selectedProtocols))
  );

  let sortedEdges = $derived(
    [...edges].sort((a, b) => sortDir * ((b[sortKey] ?? 0) - (a[sortKey] ?? 0)))
  );

  // 요약 카드용
  let summary = $derived(() => {
    if (!edges.length) return { count: 0, avgMs: 0, errorRate: 0 };
    const withLat = edges.filter(e => e.avg_latency_ms > 0);
    const avgMs = withLat.length
      ? withLat.reduce((s, e) => s + e.avg_latency_ms, 0) / withLat.length
      : 0;
    const totalReq = edges.reduce((s, e) => s + (e.total ?? 0), 0);
    const totalErr = edges.reduce((s, e) => s + (e.error ?? 0), 0);
    const errorRate = totalReq > 0 ? (totalErr / totalReq) * 100 : 0;
    return { count: edges.length, avgMs, errorRate };
  });

  function selectedProtocolKey() {
    return selectedProtocols.join(',');
  }

  async function selectEdge(e) {
    const protocols = [...selectedProtocols];
    const protocolKey = selectedProtocolKey();
    selected = e;
    if (!latencyEdgeCanFetchDetail(e, protocols)) {
      const reason = edgeMetricState(e) === 'metadata_only' ? 'metadata_only' : 'tcp_filter';
      panel = { loading: false, data: null, protocolKey, reason };
      return;
    }
    panel = { loading: true, data: null, protocolKey };
    try {
      const data = await fetchEdgeLatency(e.source, e.target, 300, protocols);
      if (selected?.id === e.id && panel.protocolKey === protocolKey) {
        panel = { loading: false, data, protocolKey };
      }
    } catch {
      if (selected?.id === e.id && panel.protocolKey === protocolKey) {
        panel = { loading: false, data: null, protocolKey };
      }
    }
  }

  async function load() {
    try {
      const data = await fetchTopology(5000, nsFilter.active);
      allEdges = data.edges ?? [];
    } catch (err) {
      console.error('latency fetch:', err);
    }
  }

  let prevNs = '';
  $effect(() => {
    const ns = nsFilter.active;
    if (ns !== prevNs) {
      prevNs = ns;
      allEdges = [];
      selected = null;
      panel = { loading: false, data: null, protocolKey: '' };
      load();
    }
  });

  onMount(() => {
    load();
    pollTimer = setInterval(load, 10000);
  });
  onDestroy(() => clearInterval(pollTimer));

  function toggleSort(key) {
    if (sortKey === key) sortDir = -sortDir;
    else { sortKey = key; sortDir = -1; }
  }
  function sortArrow(key) {
    return sortKey === key ? (sortDir === -1 ? ' ▾' : ' ▴') : '';
  }
  function fmtMs(v) {
    return v >= 100 ? `${Math.round(v)}` : v.toFixed(1);
  }
  function sampleCountText(data) {
    const count = data?.sample_count ?? 0;
    if (!data?.samples_truncated) return `${count}`;
    return `${count}/${data.sample_limit}+`;
  }
  function statusText(method) {
    return protocolStatusCountsText(method?.protocol, method?.status_counts, method?.attributes);
  }
  function methodAttributesText(method) {
    return protocolAttributesText(method?.protocol, method?.attributes);
  }
  function methodSummaryLabels(methods) {
    return protocolSummaryLabels((methods || []).map(m => m.protocol));
  }
  function protocolChecked(protocol) {
    return selectedProtocols.includes(protocol);
  }
  function toggleProtocol(protocol) {
    if (selectedProtocols.includes(protocol)) {
      selectedProtocols = selectedProtocols.filter(value => value !== protocol);
      return;
    }
    selectedProtocols = [...selectedProtocols, protocol];
  }
  function clearProtocolFilter() {
    selectedProtocols = [];
  }
  function edgeProtocolText(edge) {
    const labels = [];
    for (const protocol of edgeProtocols(edge)) {
      const label = protocolDisplayLabel(protocol);
      if (label && !labels.includes(label)) labels.push(label);
    }
    return labels.length > 0 ? labels.join('+') : '—';
  }
  function fmtTime(sec) {
    return new Date(sec * 1000).toLocaleTimeString('ko-KR', { hour: '2-digit', minute: '2-digit', second: '2-digit' });
  }

  $effect(() => {
    const visibleIds = new Set(edges.map(edge => edge.id));
    if (selected && !visibleIds.has(selected.id)) {
      selected = null;
      panel = { loading: false, data: null, protocolKey: '' };
    }
  });

  $effect(() => {
    const protocolKey = selectedProtocolKey();
    if (!selected || panel.protocolKey === protocolKey) return;
    selectEdge(selected);
  });

  // ── 시계열 차트 ──────────────────────────────────────────────
  const CHART = { w: 340, h: 130, pt: 14, pr: 12, pb: 28, pl: 44 };

  function buildChartPath(ts) {
    if (!ts || ts.length < 2) return { path: '', yTicks: [], xTicks: [] };
    const xMin = ts[0].t, xMax = ts[ts.length - 1].t;
    const yMax = Math.max(...ts.map(p => p.avg_ms)) * 1.15 || 1;
    const xRange = xMax - xMin || 1;
    const xS = x => CHART.pl + (x - xMin) / xRange * (CHART.w - CHART.pl - CHART.pr);
    const yS = y => CHART.pt + (1 - y / yMax) * (CHART.h - CHART.pt - CHART.pb);
    let d = '';
    for (let i = 0; i < ts.length; i++) {
      const cx = xS(ts[i].t), cy2 = yS(ts[i].avg_ms);
      d += (i === 0 || ts[i].t - ts[i - 1].t > 5) ? `M${cx},${cy2}` : `L${cx},${cy2}`;
    }
    const yTicks = [0, yMax * 0.5, yMax].map(v => ({ v, y: yS(v) }));
    const step = Math.ceil(ts.length / 4);
    const xTicks = ts.filter((_, i) => i % step === 0 || i === ts.length - 1)
      .map(p => ({ t: p.t, x: xS(p.t) }));
    return { path: d, yMax, yTicks, xTicks };
  }
</script>

<div class="page">
  <!-- 헤더 -->
  <div class="header">
    {#if nsFilter.active}
      <span class="ns-badge">{nsFilter.active}</span>
    {/if}
    <h2 class="title">서비스 레이턴시</h2>
    <span class="subtitle">서비스 간 레이턴시 및 트래픽 현황 (5분 윈도우)</span>
    <button class="btn-refresh" onclick={load}>새로고침</button>
  </div>

  <div class="filter-row" aria-label="프로토콜 필터">
    {#each protocolOptions as protocol}
      <label class:selected={protocolChecked(protocol.id)} title={`${protocol.label} edge만 표시합니다`}>
        <input
          type="checkbox"
          checked={protocolChecked(protocol.id)}
          onchange={() => toggleProtocol(protocol.id)}
        />
        {protocol.label}
      </label>
    {/each}
    {#if selectedProtocols.length > 0}
      <button class="filter-clear" onclick={clearProtocolFilter}>All</button>
    {/if}
  </div>

  <!-- 요약 카드 -->
  {#if edges.length > 0}
    {@const s = summary()}
    <div class="summary-row">
      <div class="card">
        <span class="card-lbl">연결 수</span>
        <span class="card-val">{s.count}</span>
      </div>
      <div class="card">
        <span class="card-lbl">전체 평균 레이턴시</span>
        <span class="card-val {s.avgMs < 50 ? 'green' : s.avgMs < 200 ? 'yellow' : 'red'}">
          {s.avgMs > 0 ? fmtMs(s.avgMs) + ' ms' : '—'}
        </span>
      </div>
      <div class="card">
        <span class="card-lbl">전체 에러율</span>
        <span class="card-val {s.errorRate < 1 ? 'green' : s.errorRate < 5 ? 'yellow' : 'red'}">
          {s.errorRate.toFixed(1)}%
        </span>
      </div>
    </div>
  {/if}

  <!-- 본문: 테이블 + 상세 패널 -->
  <div class="body">
    <!-- 테이블 -->
    <div class="table-wrap">
      {#if allEdges.length === 0}
        <div class="empty">트래픽 데이터 없음 — 잠시 후 자동 갱신됩니다.</div>
      {:else if edges.length === 0}
        <div class="empty">선택한 프로토콜의 레이턴시 edge가 없습니다.</div>
      {:else}
        <table>
          <thead>
            <tr>
              <th class="left">출발</th>
              <th class="left">도착</th>
              <th class="left">Protocol</th>
              <th onclick={() => toggleSort('total')}>요청 수{sortArrow('total')}</th>
              <th onclick={() => toggleSort('error')}>에러{sortArrow('error')}</th>
              <th onclick={() => toggleSort('success_rate')}>성공률{sortArrow('success_rate')}</th>
              <th onclick={() => toggleSort('avg_latency_ms')}>평균 레이턴시{sortArrow('avg_latency_ms')}</th>
            </tr>
          </thead>
          <tbody>
            {#each sortedEdges as e}
              {@const latCls = e.avg_latency_ms > 0 ? (e.avg_latency_ms < 50 ? 'green' : e.avg_latency_ms < 200 ? 'yellow' : 'red') : 'muted'}
              {@const rateCls = e.success_rate >= 95 ? 'green' : e.success_rate >= 80 ? 'yellow' : 'red'}
              <tr
                class:selected={selected?.id === e.id}
                onclick={() => selectEdge(e)}
              >
                <td class="left node-cell">{e.source}</td>
                <td class="left node-cell">{e.target}</td>
                <td class="left"><span class="protocol-cell">{edgeProtocolText(e)}</span></td>
                <td>{(e.total ?? 0).toLocaleString()}</td>
                <td class={e.error > 0 ? 'red' : 'muted'}>{(e.error ?? 0).toLocaleString()}</td>
                <td class={rateCls}>{(e.success_rate ?? 0).toFixed(1)}%</td>
                <td class={latCls}>{e.avg_latency_ms > 0 ? fmtMs(e.avg_latency_ms) + ' ms' : '—'}</td>
              </tr>
            {/each}
          </tbody>
        </table>
      {/if}
    </div>

    <!-- 상세 패널 -->
    {#if selected}
      <div class="detail-panel" data-testid="latency-detail-panel">
        <div class="detail-header">
          <div class="route">
            <span class="node-tag">{selected.source}</span>
            <span class="arrow">→</span>
            <span class="node-tag">{selected.target}</span>
          </div>
          <button class="close-btn" onclick={() => { selected = null; panel = { loading: false, data: null, protocolKey: '' }; }}>✕</button>
        </div>

        {#if panel.loading}
          <div class="detail-loading">percentile 계산 중...</div>
        {:else if panel.reason === 'tcp_filter'}
          <div class="detail-loading detail-state">
            TCP 필터는 connection hint만 표시합니다. method, status, latency 같은 semantic metric은 HTTP/gRPC/DNS 등 semantic protocol 필터 또는 All에서 확인합니다.
          </div>
        {:else if panel.reason === 'metadata_only'}
          <div class="detail-loading detail-state">
            Service backend metadata edge에는 요청 수, 성공률, 레이턴시 같은 semantic metric이 없습니다.
          </div>
        {:else if !panel.data}
          <div class="detail-loading">데이터를 불러올 수 없습니다.</div>
        {:else}
          {@const d = panel.data}
          {@const chart = buildChartPath(d.timeseries)}

          <div class="stat-grid">
            <div class="stat">
              <span class="lbl">평균</span>
              <span class="val">{d.avg_latency_ms > 0 ? fmtMs(d.avg_latency_ms) + ' ms' : '—'}</span>
            </div>
            <div class="stat">
              <span class="lbl">P50</span>
              <span class="val {d.p50_ms > 200 ? 'red' : d.p50_ms > 50 ? 'yellow' : 'green'}">
                {d.p50_ms > 0 ? fmtMs(d.p50_ms) + ' ms' : '—'}
              </span>
            </div>
            <div class="stat">
              <span class="lbl">P95</span>
              <span class="val {d.p95_ms > 200 ? 'red' : d.p95_ms > 50 ? 'yellow' : 'green'}">
                {d.p95_ms > 0 ? fmtMs(d.p95_ms) + ' ms' : '—'}
              </span>
            </div>
            <div class="stat">
              <span class="lbl">P99</span>
              <span class="val {d.p99_ms > 200 ? 'red' : d.p99_ms > 50 ? 'yellow' : 'green'}">
                {d.p99_ms > 0 ? fmtMs(d.p99_ms) + ' ms' : '—'}
              </span>
            </div>
            <div class="stat">
              <span class="lbl">샘플</span>
              <span class="val muted">{sampleCountText(d)}</span>
            </div>
          </div>

          {#if d.samples_truncated}
            <div class="edge-note">레이턴시 percentile은 최신 {d.sample_limit}개 sample 기준입니다. 매칭 이벤트 수와 summary count는 스캔된 window 전체 기준입니다.</div>
          {/if}

          {#if d.methods && d.methods.length > 0}
            {@const summaryLabels = methodSummaryLabels(d.methods)}
            <div class="method-section">
              <div class="chart-label">{summaryLabels.section}{d.method_summaries_truncated ? ` · top ${d.method_summary_limit}/${d.method_summary_count}` : ''}</div>
              {#if d.method_summaries_truncated}
                <div class="edge-note">{summaryLabels.truncated}</div>
              {/if}
              <div class="method-list">
                {#each d.methods as m}
                  <div class="method-row">
                    <div class="method-main">
                      <span class="method-proto">{protocolDisplayLabel(m.protocol)}</span>
                      <span class="method-name">{m.method}</span>
                      <span class="method-path" title={m.path}>{m.path || '—'}</span>
                    </div>
                    <div class="method-meta">
                      <span>{m.total} req</span>
                      <span class={m.error > 0 ? 'red' : 'green'}>{Math.round(m.success_rate)}%</span>
                      <span>{m.avg_latency_ms > 0 ? fmtMs(m.avg_latency_ms) + ' ms' : '—'}</span>
                      <span class="status-counts">{statusText(m)}</span>
                    </div>
                    {#if methodAttributesText(m)}
                      <div class="method-attrs" title={methodAttributesText(m)}>{methodAttributesText(m)}</div>
                    {/if}
                  </div>
                {/each}
              </div>
            </div>
          {/if}

          {#if d.timeseries && d.timeseries.length >= 2}
            <div class="chart-label">평균 레이턴시 (5분)</div>
            <svg width={CHART.w} height={CHART.h} class="chart">
              {#each chart.yTicks as tick}
                <line x1={CHART.pl} y1={tick.y} x2={CHART.w - CHART.pr} y2={tick.y} class="grid-line" />
                <text x={CHART.pl - 4} y={tick.y + 4} class="axis-label" text-anchor="end">{fmtMs(tick.v)}</text>
              {/each}
              {#each chart.xTicks as tick}
                <text x={tick.x} y={CHART.h - 6} class="axis-label" text-anchor="middle">{fmtTime(tick.t).slice(-8)}</text>
              {/each}
              <path d={chart.path} class="chart-line" />
              <line x1={CHART.pl} y1={CHART.pt} x2={CHART.pl} y2={CHART.h - CHART.pb} class="axis" />
              <line x1={CHART.pl} y1={CHART.h - CHART.pb} x2={CHART.w - CHART.pr} y2={CHART.h - CHART.pb} class="axis" />
            </svg>
          {:else}
            <div class="detail-loading" style="font-size:11px">시계열 데이터 없음</div>
          {/if}

          <!-- 시간별 테이블 -->
          {#if d.timeseries && d.timeseries.length > 0}
            <div class="ts-section">
              <div class="chart-label">초별 상세</div>
              <div class="ts-wrap">
                <table class="ts-table">
                  <thead>
                    <tr><th>시각</th><th>평균 ms</th><th>요청</th><th>성공</th></tr>
                  </thead>
                  <tbody>
                    {#each [...d.timeseries].reverse() as p}
                      <tr>
                        <td>{fmtTime(p.t)}</td>
                        <td class="{p.avg_ms < 50 ? 'green' : p.avg_ms < 200 ? 'yellow' : 'red'}">{fmtMs(p.avg_ms)}</td>
                        <td>{p.total}</td>
                        <td class="{p.success === p.total ? 'green' : 'yellow'}">{p.success}</td>
                      </tr>
                    {/each}
                  </tbody>
                </table>
              </div>
            </div>
          {/if}
        {/if}
      </div>
    {/if}
  </div>
</div>

<style>
  .page {
    display: flex;
    flex-direction: column;
    height: 100%;
    overflow: hidden;
  }

  /* 헤더 */
  .header {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 14px 28px;
    border-bottom: 1px solid #1e293b;
    flex-shrink: 0;
  }
  .title { font-size: 15px; font-weight: 700; color: #e2e8f0; }
  .subtitle { font-size: 12px; color: #475569; flex: 1; }
  .ns-badge {
    font-size: 11px; padding: 3px 10px; border-radius: 99px; font-weight: 500;
    background: #1e1b4b; color: #a5b4fc;
  }
  .btn-refresh {
    padding: 5px 14px; border-radius: 6px; border: 1px solid #334155;
    background: #1e293b; color: #e2e8f0; font-size: 12px; cursor: pointer;
  }
  .btn-refresh:hover { background: #334155; }

  .filter-row {
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
    padding: 10px 28px;
    border-bottom: 1px solid #1e293b;
    flex-shrink: 0;
  }
  .filter-row label {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    min-height: 28px;
    padding: 4px 8px;
    border: 1px solid #1e293b;
    border-radius: 6px;
    background: #0f172a;
    color: #94a3b8;
    font-size: 12px;
    line-height: 1.2;
    cursor: pointer;
    white-space: nowrap;
  }
  .filter-row label.selected {
    border-color: #6366f1;
    background: #1e1b4b;
    color: #c4b5fd;
  }
  .filter-row input[type="checkbox"] {
    width: 13px;
    height: 13px;
    accent-color: #6366f1;
    cursor: pointer;
  }
  .filter-clear {
    min-height: 28px;
    padding: 4px 9px;
    border: 1px solid #334155;
    border-radius: 6px;
    background: #1e293b;
    color: #e2e8f0;
    font-size: 12px;
    cursor: pointer;
  }
  .filter-clear:hover { background: #334155; }

  /* 요약 카드 */
  .summary-row {
    display: flex;
    gap: 12px;
    padding: 12px 28px;
    border-bottom: 1px solid #1e293b;
    flex-shrink: 0;
  }
  .card {
    display: flex; flex-direction: column; gap: 3px;
    background: #0c111a; border: 1px solid #1e293b;
    border-radius: 8px; padding: 10px 18px; min-width: 130px;
  }
  .card-lbl { font-size: 11px; color: #475569; }
  .card-val { font-size: 18px; font-weight: 700; color: #e2e8f0; }

  /* 본문 */
  .body {
    display: flex;
    flex: 1;
    overflow: hidden;
  }

  /* 테이블 영역 */
  .table-wrap {
    flex: 1;
    overflow: auto;
  }
  .empty { color: #475569; font-size: 13px; text-align: center; padding: 48px; }

  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 12px;
  }
  thead th {
    position: sticky;
    top: 0;
    background: #0a0e17;
    color: #64748b;
    font-weight: 500;
    padding: 8px 18px;
    border-bottom: 1px solid #1e293b;
    white-space: nowrap;
    text-align: right;
    cursor: pointer;
    user-select: none;
  }
  thead th:hover { color: #94a3b8; }
  thead th.left { text-align: left; cursor: default; }
  thead th.left:hover { color: #64748b; }

  tbody td {
    padding: 7px 18px;
    border-bottom: 1px solid #0c111a;
    color: #94a3b8;
    text-align: right;
  }
  tbody td.left { text-align: left; }
  tbody tr { cursor: pointer; }
  tbody tr:hover td { background: #0f1928; }
  tbody tr.selected td { background: #1a1f35; }

  .node-cell {
    font-family: monospace; font-size: 11px;
    max-width: 220px; overflow: hidden;
    text-overflow: ellipsis; white-space: nowrap;
    color: #a5b4fc;
  }
  .protocol-cell {
    display: inline-flex;
    align-items: center;
    min-height: 20px;
    padding: 1px 6px;
    border: 1px solid #164e63;
    border-radius: 4px;
    color: #38bdf8;
    font-size: 10px;
    line-height: 1.3;
    white-space: nowrap;
  }
  .green  { color: #4ade80; }
  .yellow { color: #facc15; }
  .red    { color: #f87171; }
  .muted  { color: #475569; }

  /* 상세 패널 */
  .detail-panel {
    width: 380px;
    flex-shrink: 0;
    border-left: 1px solid #1e293b;
    overflow-y: auto;
    padding: 16px;
    background: #0a0e17;
  }

  .detail-header {
    display: flex;
    align-items: flex-start;
    justify-content: space-between;
    margin-bottom: 14px;
  }
  .route {
    display: flex; align-items: center; gap: 6px; flex-wrap: wrap;
  }
  .node-tag {
    font-family: monospace; font-size: 11px;
    background: #1e1b4b; color: #a5b4fc;
    padding: 2px 7px; border-radius: 4px;
    max-width: 150px; overflow: hidden;
    text-overflow: ellipsis; white-space: nowrap;
  }
  .arrow { color: #475569; font-size: 13px; }
  .close-btn {
    background: transparent; border: none; color: #475569;
    font-size: 14px; cursor: pointer; padding: 2px 6px;
    border-radius: 4px; line-height: 1; flex-shrink: 0;
  }
  .close-btn:hover { color: #e2e8f0; background: #1e293b; }

  .stat-grid {
    display: grid; grid-template-columns: 1fr 1fr;
    gap: 8px; margin-bottom: 14px;
  }
  .stat {
    background: #0f1117; border: 1px solid #1e293b;
    border-radius: 6px; padding: 8px 12px;
    display: flex; flex-direction: column; gap: 2px;
  }
  .stat .lbl { font-size: 10px; color: #475569; }
  .stat .val { font-size: 16px; font-weight: 700; color: #e2e8f0; }
  .stat .val.green  { color: #4ade80; }
  .stat .val.yellow { color: #facc15; }
  .stat .val.red    { color: #f87171; }
  .stat .val.muted  { color: #64748b; font-size: 13px; font-weight: 400; }

  .detail-loading { color: #475569; font-size: 12px; text-align: center; padding: 20px 0; }
  .detail-state {
    color: #94a3b8;
    line-height: 1.5;
    text-align: left;
    background: #0f1117;
    border: 1px solid #1e293b;
    border-radius: 6px;
    padding: 12px;
  }

  .chart-label { font-size: 10px; color: #475569; margin-bottom: 4px; margin-top: 2px; }
  .edge-note {
    border: 1px solid #334155;
    border-radius: 6px;
    background: #111827;
    color: #94a3b8;
    font-size: 11px;
    line-height: 1.45;
    padding: 8px 9px;
    margin: -2px 0 12px;
  }
  .method-section { margin-bottom: 14px; }
  .method-list {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .method-row {
    background: #0f1117;
    border: 1px solid #1e293b;
    border-radius: 6px;
    padding: 7px 8px;
  }
  .method-main {
    display: grid;
    grid-template-columns: auto auto 1fr;
    gap: 6px;
    align-items: center;
    min-width: 0;
    margin-bottom: 5px;
  }
  .method-proto {
    font-size: 9px;
    text-transform: uppercase;
    color: #38bdf8;
    border: 1px solid #164e63;
    border-radius: 4px;
    padding: 1px 4px;
    line-height: 1.4;
  }
  .method-name {
    font-size: 11px;
    color: #e2e8f0;
    font-weight: 700;
    white-space: nowrap;
  }
  .method-path {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: #94a3b8;
    font-family: monospace;
    font-size: 10px;
  }
  .method-meta {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    color: #64748b;
    font-size: 10px;
  }
  .method-attrs {
    margin-top: 5px;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: #7dd3fc;
    font-family: monospace;
    font-size: 10px;
  }
  .status-counts {
    font-family: monospace;
  }
  .chart { display: block; margin-bottom: 14px; }
  .chart-line { fill: none; stroke: #6366f1; stroke-width: 1.5; stroke-linejoin: round; stroke-linecap: round; }
  .grid-line  { stroke: #1e293b; stroke-width: 1; }
  .axis       { stroke: #334155; stroke-width: 1; }
  .axis-label { fill: #475569; font-size: 9px; font-family: monospace; }

  /* 시간별 미니 테이블 */
  .ts-section { margin-top: 4px; }
  .ts-wrap { max-height: 200px; overflow-y: auto; }
  .ts-table { width: 100%; border-collapse: collapse; font-size: 11px; }
  .ts-table th {
    position: sticky; top: 0;
    background: #0a0e17; color: #475569; font-weight: 500;
    padding: 4px 8px; border-bottom: 1px solid #1e293b; text-align: right;
  }
  .ts-table th:first-child { text-align: left; }
  .ts-table td {
    padding: 3px 8px; border-bottom: 1px solid #0c111a;
    color: #64748b; text-align: right;
  }
  .ts-table td:first-child { text-align: left; }
  .ts-table .green  { color: #4ade80; }
  .ts-table .yellow { color: #facc15; }
  .ts-table .red    { color: #f87171; }
</style>
