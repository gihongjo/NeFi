<script>
  import { onMount, onDestroy } from 'svelte';
  import AgentStatusBadge from '../components/AgentStatusBadge.svelte';
  import { fetchTopology, fetchEdgeLatency } from '../api/client.js';
  import { settings } from '../lib/settings.svelte.js';
  import { THEMES } from '../lib/themes.js';
  import { nsFilter } from '../lib/ns.svelte.js';
  import {
    protocolAttributesText,
    protocolDisplayLabel,
    protocolFilterOptions,
    protocolSelectionAllowsSemanticLatency,
    protocolStatusCountsText,
    protocolSummaryLabels,
  } from '../lib/protocols.js';
  import {
    buildTopologyGraph,
    edgeHasMetricDetails,
    edgeKind,
    edgeMethodCountText,
    edgeMetricState,
    edgeObservedBy,
    edgeObservationCount,
    edgeObservationSummaries,
    edgePanelDisplay,
    edgeProtocols,
    edgeTooltipDisplay,
    emptyTopologySummary,
    latencyEdgeCanFetchDetail,
  } from '../lib/topologyGraph.js';

  // cytoscape + dagre를 lazy load — Dashboard 진입 시 번들 로드 안 함
  async function loadCytoscape() {
    const [cy, dagre] = await Promise.all([
      import('cytoscape'),
      import('cytoscape-dagre'),
    ]);
    cy.default.use(dagre.default);
    return cy.default;
  }

  const DAGRE_LAYOUT = {
    name: 'dagre',
    rankDir: 'LR',
    nodeSep: 70,
    rankSep: 140,
    padding: 40,
    animate: true,
    animationDuration: 400,
    animationEasing: 'ease-out',
  };

  let container = $state(null);
  let limit = $state(5000);
  let showTrafficMetrics = $state(true);
  let showProtocolObservations = $state(true);
  let showTcpHints = $state(true);
  let showServiceBackends = $state(true);
  let showConnectedOnly = $state(false);
  let selectedProtocols = $state([]);
  let visibleSummary = $state(emptyTopologySummary());
  let tooltip = $state({ visible: false, html: '', x: 0, y: 0 });

  // 노드 정렬 자동화
  let autoLayout = $state(false);
  let autoLayoutMin = $state(5); // 분 단위
  let autoLayoutTimer = null;
  let nextLayoutIn = $state(0);  // 카운트다운 (초)
  let countdownTimer = null;

  let cy = null;
  let layoutDone = false;
  let pollTimer = null;
  let currentData = $state(null);
  let loading = $state(true);
  let loadError = $state('');

  // ── 엣지 레이턴시 패널 ────────────────────────────────────────
  let panel = $state({ visible: false, loading: false, data: null, src: '', dst: '', edge: null });

  // SVG 라인 차트 계산
  const CHART = { w: 340, h: 120, pt: 14, pr: 8, pb: 28, pl: 44 };

  function buildChartPath(ts) {
    if (!ts || ts.length < 2) return { path: '', points: [], yMax: 0, xMin: 0, xMax: 0 };
    const xMin = ts[0].t, xMax = ts[ts.length - 1].t;
    const yMax = Math.max(...ts.map(p => p.avg_ms)) * 1.15 || 1;
    const xRange = xMax - xMin || 1;
    const xS = x => CHART.pl + (x - xMin) / xRange * (CHART.w - CHART.pl - CHART.pr);
    const yS = y => CHART.pt + (1 - y / yMax) * (CHART.h - CHART.pt - CHART.pb);

    // gap 처리: 연속하지 않는 포인트는 M으로 끊음
    let d = '';
    for (let i = 0; i < ts.length; i++) {
      const cx = xS(ts[i].t), cy2 = yS(ts[i].avg_ms);
      if (i === 0 || ts[i].t - ts[i - 1].t > 5) {
        d += `M${cx},${cy2}`;
      } else {
        d += `L${cx},${cy2}`;
      }
    }

    // y축 눈금 (3개)
    const yTicks = [0, yMax * 0.5, yMax].map(v => ({ v, y: yS(v) }));
    // x축 눈금 (최대 4개)
    const step = Math.ceil(ts.length / 4);
    const xTicks = ts.filter((_, i) => i % step === 0 || i === ts.length - 1)
      .map(p => ({ t: p.t, x: xS(p.t) }));

    return { path: d, yMax, xMin, xMax, yTicks, xTicks };
  }

  function fmtTime(sec) {
    return new Date(sec * 1000).toLocaleTimeString('ko-KR', { hour: '2-digit', minute: '2-digit', second: '2-digit' });
  }

  function fmtMs(v) {
    return v >= 100 ? `${Math.round(v)}` : v.toFixed(1);
  }

  function statusText(method) {
    return protocolStatusCountsText(method?.protocol, method?.status_counts, method?.attributes);
  }

  function methodAttributesText(method) {
    return protocolAttributesText(method?.protocol, method?.attributes);
  }

  function methodCountText(edge) {
    return edgeMethodCountText(edge);
  }

  function edgeSummaryLabels(edge) {
    return protocolSummaryLabels(edge?.confirmed_protocols || edgeProtocols(edge));
  }

  function methodSummaryLabels(methods) {
    return protocolSummaryLabels((methods || []).map(m => m.protocol));
  }

  const protocolOptions = protocolFilterOptions();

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

  function selectedProtocolKey() {
    return selectedProtocols.join(',');
  }

  function sampleCountText(data) {
    const count = data?.sample_count || 0;
    if (!data?.samples_truncated) return `${count}`;
    const total = data?.total_latency_samples || count;
    return `${count}/${total}`;
  }

  // ── 엣지 레이턴시 패널 열기 ───────────────────────────────────
  async function openEdgePanel(src, dst, edge = null) {
    const shouldFetchLatency = edgeCanFetchLatency(edge);
    const protocols = [...selectedProtocols];
    const protocolKey = selectedProtocolKey();
    panel = { visible: true, loading: shouldFetchLatency, data: null, src, dst, edge, protocolKey };
    if (!shouldFetchLatency) return;

    try {
      const data = await fetchEdgeLatency(src, dst, 300, protocols);
      if (panel.visible && panel.src === src && panel.dst === dst && panel.protocolKey === protocolKey) {
        panel = { ...panel, loading: false, data };
      }
    } catch {
      if (panel.visible && panel.src === src && panel.dst === dst && panel.protocolKey === protocolKey) {
        panel = { ...panel, loading: false };
      }
    }
  }

  $effect(() => {
    const protocolKey = selectedProtocolKey();
    if (!panel.visible || !panel.edge || panel.protocolKey === protocolKey) return;
    openEdgePanel(panel.src, panel.dst, panel.edge);
  });

  function topologyTestHookEnabled() {
    return typeof window !== 'undefined' && new URLSearchParams(window.location.search).has('__nefi_test');
  }

  function publishTopologyTestHook() {
    if (!topologyTestHookEnabled()) return;
    window.__nefiTopologyTest = {
      summary: () => visibleSummary,
      selectEdge: (id) => {
        const edge = cy?.getElementById(id);
        if (!edge || edge.empty()) return false;
        edge.select();
        const d = edge.data();
        openEdgePanel(d.source, d.target, d);
        return true;
      },
    };
  }

  // ── 레이아웃 실행 ──────────────────────────────────────────────
  function runLayout() {
    if (!cy) return;
    cy.layout(DAGRE_LAYOUT).run();
    resetCountdown();
  }

  function resetCountdown() {
    nextLayoutIn = autoLayoutMin * 60;
  }

  // 자동 정렬 타이머 관리
  $effect(() => {
    clearInterval(autoLayoutTimer);
    clearInterval(countdownTimer);

    if (autoLayout) {
      resetCountdown();

      autoLayoutTimer = setInterval(() => {
        runLayout();
      }, autoLayoutMin * 60 * 1000);

      countdownTimer = setInterval(() => {
        nextLayoutIn = Math.max(0, nextLayoutIn - 1);
      }, 1000);
    }
  });

  function formatCountdown(sec) {
    const m = Math.floor(sec / 60);
    const s = sec % 60;
    return m > 0 ? `${m}분 ${s}초` : `${s}초`;
  }

  // ── 테마 기반 cytoscape 스타일 빌드 ──────────────────────────
  function buildCyStyle() {
    const tv = (THEMES[settings.themeId] || THEMES.dark).vars;
    const g = settings.graph;
    return [
      {
        selector: 'node',
        style: {
          'background-color': tv['--c-node'],
          'border-color':     tv['--c-node-border'],
          'border-width':     2,
          'label':            'data(label)',
          'color':            tv['--c-node-text'],
          'font-size':        '11px',
          'text-valign':      'bottom',
          'text-margin-y':    6,
          'width':            g.nodeSize,
          'height':           g.nodeSize,
          'shape':            g.nodeShape,
        },
      },
      {
        selector: 'node[type = "node"]',
        style: {
          'shape':            'hexagon',
          'background-color': '#38bdf8',
          'border-color':     '#0e7490',
        },
      },
      {
        selector: 'node[type = "service"]',
        style: {
          'shape':            'round-rectangle',
          'background-color': '#f59e0b',
          'border-color':     '#b45309',
        },
      },
      {
        selector: 'node[type = "loopback"]',
        style: {
          'shape':            'tag',
          'background-color': '#2dd4bf',
          'border-color':     '#0f766e',
        },
      },
      {
        selector: 'node[type = "external_ip"]',
        style: {
          'shape':            'diamond',
          'background-color': '#a78bfa',
          'border-color':     '#7c3aed',
        },
      },
      {
        selector: 'node[type = "external"]',
        style: {
          'shape':            'vee',
          'background-color': '#94a3b8',
          'border-color':     '#475569',
        },
      },
      {
        selector: 'edge',
        style: {
          'width':                g.edgeWidth,
          'line-color':           'data(color)',
          'target-arrow-color':   'data(color)',
          'target-arrow-shape':   g.arrowShape,
          'curve-style':          g.edgeCurve,
          'opacity':              0.8,
          'label':                'data(label)',
          'font-size':            '9px',
          'font-weight':          700,
          'color':                'data(label_color)',
          'text-background-color': 'data(label_bg)',
          'text-background-opacity': 0.92,
          'text-background-padding': '3px',
          'text-background-shape': 'roundrectangle',
          'text-rotation':        'autorotate',
          'min-zoomed-font-size':  5,
        },
      },
      {
        selector: 'edge[metric_state = "tcp_only"]',
        style: {
          'line-style':           'dashed',
          'opacity':              0.62,
        },
      },
      {
        selector: 'edge[kind = "service_backend"]',
        style: {
          'line-style':           'dotted',
          'width':                Math.max(1, g.edgeWidth - 1),
          'opacity':              0.48,
        },
      },
      {
        selector: 'node:selected',
        style: { 'border-color': tv['--c-accent-text'], 'border-width': 3 },
      },
      {
        selector: 'edge:selected',
        style: { 'width': g.edgeWidth + 2, 'opacity': 1 },
      },
    ];
  }

  // 설정 변경 시 cy 스타일 실시간 반영
  $effect(() => {
    // 추적: themeId + 모든 graph 설정
    const _track = settings.themeId + settings.graph.nodeShape + settings.graph.nodeSize
      + settings.graph.edgeWidth + settings.graph.edgeCurve + settings.graph.arrowShape;
    if (cy) cy.style(buildCyStyle()).update();
  });

  function edgeCanFetchLatency(edge) {
    if (!edge) return false;
    return latencyEdgeCanFetchDetail(edge, selectedProtocols);
  }

  function edgePanelDisplayFor(edge) {
    const display = edgePanelDisplay(edge);
    display.showObservedCount = edgeObservationCount(edge, selectedProtocols) > 0;
    if (!edgeHasMetricDetails(edge) || edgeCanFetchLatency(edge)) return display;
    return {
      ...display,
      metricState: display.showObservedCount ? 'protocol_only' : 'tcp_only',
      showTrafficCounters: false,
      showSemanticCount: false,
      showMethodCount: false,
      showTCPHintCount: (edge?.tcp_hint_count || 0) > 0,
      showMethodTruncation: false,
    };
  }

  function edgeKindLabel(edge) {
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') return 'Service backend';
    if (kind === 'tcp_hint') return 'TCP hint';
    if (kind === 'protocol_observation') return 'Protocol observation';
    return 'Traffic metric';
  }

  function edgeStateTitle(edge) {
    if (edgePanelDisplayFor(edge).metricState === 'protocol_only') return 'Outcome unconfirmed';
    if (edgeHasMetricDetails(edge) && !protocolSelectionAllowsSemanticLatency(selectedProtocols)) {
      return 'TCP filter only';
    }
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') return 'Service backend metadata';
    if (kind === 'tcp_hint') return 'TCP connection only';
    if (kind === 'protocol_observation') return 'Outcome unconfirmed';
    return 'No latency samples';
  }

  function edgeStateDescription(edge) {
    if (edgePanelDisplayFor(edge).metricState === 'protocol_only') return '발행·구독·전달을 관측했습니다. 확인된 응답이 아니므로 성공률과 레이턴시 집계에는 포함하지 않습니다.';
    if (edgeHasMetricDetails(edge) && !protocolSelectionAllowsSemanticLatency(selectedProtocols)) {
      return 'TCP 필터는 connection hint만 표시합니다. method, status, latency 같은 semantic metric은 HTTP/gRPC/DNS 등 semantic protocol 필터 또는 All에서 확인합니다.';
    }
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') {
      return 'Service selector와 backend workload 관계입니다. 요청 수, 성공률, 레이턴시는 없습니다.';
    }
    if (kind === 'tcp_hint') {
      return 'ESTABLISHED socket에서 확인한 연결입니다. HTTP/gRPC method, status, latency는 없습니다.';
    }
    if (kind === 'protocol_observation') return '발행·구독·전달을 관측했습니다. 확인된 응답이 아니므로 성공률과 레이턴시 집계에는 포함하지 않습니다.';
    return 'Semantic event는 있으나 현재 window에서 latency sample이 없습니다.';
  }

  function edgeMetricStateLabel(edge) {
    if (edgePanelDisplayFor(edge).metricState === 'protocol_only') return 'outcome unconfirmed';
    if (edgeHasMetricDetails(edge) && !protocolSelectionAllowsSemanticLatency(selectedProtocols)) return 'TCP only';
    const state = edgeMetricState(edge || {});
    if (state === 'metadata_only') return 'metadata only';
    if (state === 'tcp_only') return 'TCP only';
    if (state === 'protocol_only') return 'outcome unconfirmed';
    return 'metrics';
  }

  function observedLabel(value) {
    if (value === 'both') return 'multiple sources';
    if (value === 'protocol_observation') return 'protocol observation';
    if (value === 'conn_hint') return 'TCP hint';
    if (value === 'service_backend') return 'service backend';
    return 'metrics';
  }

  function edgeSources(edge) {
    if (Array.isArray(edge?.observation_sources) && edge.observation_sources.length > 0) {
      return edge.observation_sources;
    }
    return [edgeObservedBy(edge || {})];
  }

  function edgeProtocolText(edge) {
    const protocols = edgeProtocols(edge);
    return protocols.length ? protocols.map(protocolDisplayLabel).join(' + ') : '—';
  }

  function edgeSourceText(edge) {
    return edgeSources(edge).map(observedLabel).join(' + ');
  }

  function endpointTypeLabel(value) {
    if (value === 'node') return 'node';
    if (value === 'service') return 'service';
    if (value === 'loopback') return 'loopback';
    if (value === 'external_ip') return 'external IP';
    if (value === 'external') return 'external';
    return 'workload';
  }

  // ── elements 빌드 ──────────────────────────────────────────────
  function buildGraph(data, nsFilter) {
    return buildTopologyGraph(data, {
      namespaceFilter: nsFilter,
      showTrafficMetrics,
      showProtocolObservations,
      showTcpHints,
      showServiceBackends,
      showConnectedOnly,
      protocolFilter: selectedProtocols,
    });
  }

  // ── cy 초기 생성 ───────────────────────────────────────────────
  async function initCy(elements) {
    const cytoscape = await loadCytoscape();
    cy = cytoscape({
      container,
      style: buildCyStyle(),
      layout: { ...DAGRE_LAYOUT, animate: false },
      elements,
    });

    cy.one('layoutstop', () => { layoutDone = true; });

    cy.on('mouseover', 'node', (e) => {
      const d = e.target.data();
      const pos = e.originalEvent;
      const kind = d.workload_kind
        ? `<div><span class="lbl">Kind</span> ${d.workload_kind}</div>`
        : '';
      tooltip = {
        visible: true,
        html: `<div><span class="lbl">Type</span> ${endpointTypeLabel(d.type)}</div>${kind}<div><span class="lbl">Name</span> ${d.label}</div><div><span class="lbl">Namespace</span> ${d.namespace || '—'}</div>`,
        x: pos.clientX + 14,
        y: pos.clientY + 14,
      };
    });

    cy.on('mouseover', 'edge', (e) => {
      const d = e.target.data();
      const pos = e.originalEvent;
      const observed = `<div><span class="lbl">관측</span> ${edgeSourceText(d)}</div>`;
      const protocols = `<div><span class="lbl">프로토콜</span> ${edgeProtocolText(d)}</div>`;
      const summaryLabels = edgeSummaryLabels(d);
      const counts = `<div><span class="lbl">카운트</span> semantic ${d.semantic_count || 0} / TCP ${d.tcp_hint_count || 0} / ${summaryLabels.count} ${methodCountText(d)}</div>`;
      const tcpCount = `<div><span class="lbl">TCP hints</span> ${(d.tcp_hint_count || 0).toLocaleString()}</div>`;
      const observationCount = edgeObservationCount(d, selectedProtocols);
      const observations = observationCount > 0 ? `<div><span class="lbl">미확인 관측</span> ${observationCount.toLocaleString()}</div>` : '';
      const methodCap = d.method_keys_truncated
        ? `<div><span class="lbl">상세</span> ${summaryLabels.cap}</div>`
        : '';
      const lastSeen = d.last_seen
        ? `<div><span class="lbl">최근</span> ${fmtTime(d.last_seen)}</div>`
        : '';
      const tooltipDisplay = edgeTooltipDisplay(d);
      if (edgeHasMetricDetails(d) && !edgeCanFetchLatency(d)) {
        tooltipDisplay.metricState = observationCount > 0 ? 'protocol_only' : 'tcp_only';
        tooltipDisplay.showMetricAbsent = true;
        tooltipDisplay.showTCPHintCount = (d.tcp_hint_count || 0) > 0;
        tooltipDisplay.meaning = observationCount > 0 ? 'Protocol observation; outcome unconfirmed' : 'TCP connection only';
      }
      if (tooltipDisplay.metricState === 'metadata_only') {
        tooltip = {
          visible: true,
          html: `
            <div><span class="lbl">경로</span> ${d.source} → ${d.target}</div>
            ${observed}
            <div><span class="lbl">의미</span> ${tooltipDisplay.meaning}</div>
            <div><span class="lbl">Metric</span> 없음</div>
          `,
          x: pos.clientX + 14,
          y: pos.clientY + 14,
        };
        return;
      }
      if (tooltipDisplay.metricState === 'tcp_only' || tooltipDisplay.metricState === 'protocol_only') {
        tooltip = {
          visible: true,
          html: `
            <div><span class="lbl">경로</span> ${d.source} → ${d.target}</div>
            ${observed}
            ${tooltipDisplay.showProtocol ? protocols : ''}
            <div><span class="lbl">의미</span> ${tooltipDisplay.meaning}</div>
            ${tooltipDisplay.showTCPHintCount ? tcpCount : ''}
            ${observations}
            ${tooltipDisplay.showMetricAbsent ? '<div><span class="lbl">Metric</span> 없음</div>' : ''}
            ${tooltipDisplay.showLastSeen ? lastSeen : ''}
          `,
          x: pos.clientX + 14,
          y: pos.clientY + 14,
        };
        return;
      }
      const cls = d.success_rate >= 95 ? 'green' : d.success_rate >= 80 ? 'yellow' : 'red';
      const latency = d.avg_latency_ms > 0
        ? `<div><span class="lbl">레이턴시</span> <span class="${d.avg_latency_ms < 50 ? 'green' : d.avg_latency_ms < 200 ? 'yellow' : 'red'}">${d.avg_latency_ms.toFixed(1)} ms</span></div>`
        : '';
      tooltip = {
        visible: true,
        html: `
          <div><span class="lbl">경로</span> ${d.source} → ${d.target}</div>
          ${observed}
          ${protocols}
          <div><span class="lbl">요청</span> ${(d.total || 0).toLocaleString()}</div>
          <div><span class="lbl">성공</span> <span class="green">${(d.success || 0).toLocaleString()}</span></div>
          <div><span class="lbl">에러</span> <span class="red">${(d.error || 0).toLocaleString()}</span></div>
          <div><span class="lbl">성공률</span> <span class="${cls}">${(d.success_rate || 0).toFixed(1)}%</span></div>
          ${tooltipDisplay.showCounts ? counts : ''}
          ${observations}
          ${tooltipDisplay.showMethodTruncation ? methodCap : ''}
          ${latency}
          ${tooltipDisplay.showLastSeen ? lastSeen : ''}
        `,
        x: pos.clientX + 14,
        y: pos.clientY + 14,
      };
    });

    cy.on('mousemove', (e) => {
      if (tooltip.visible) {
        tooltip = { ...tooltip, x: e.originalEvent.clientX + 14, y: e.originalEvent.clientY + 14 };
      }
    });

    cy.on('mouseout', () => { tooltip = { ...tooltip, visible: false }; });

    // 엣지 클릭 → 엣지 상세 패널
    cy.on('tap', 'edge', (e) => {
      const d = e.target.data();
      e.target.select();
      openEdgePanel(d.source, d.target, d);
    });

    // 캔버스 빈 곳 클릭 → 패널 닫기
    cy.on('tap', (e) => {
      if (e.target === cy) {
        cy.$(':selected').unselect();
        panel = { ...panel, visible: false };
      }
    });

    publishTopologyTestHook();
  }

  // ── 데이터 갱신 (노드 위치 유지) ──────────────────────────────
  function updateCy(elements) {
    if (!cy) return;
    const existingNodeIds = new Set(cy.nodes().map(n => n.id()));
    const newNodeIds = new Set(elements.filter(e => !e.data.source).map(e => e.data.id));

    cy.nodes().forEach(n => { if (!newNodeIds.has(n.id())) cy.remove(n); });
    cy.edges().remove();

    const addedIds = [];
    elements.forEach(el => {
      if (!el.data.source) {
        if (!existingNodeIds.has(el.data.id)) {
          cy.add(el);
          addedIds.push(el.data.id);
        } else {
          cy.getElementById(el.data.id).data(el.data);
        }
      }
    });

    elements.forEach(el => { if (el.data.source) cy.add(el); });

    // 새 노드가 추가됐으면 전체 재정렬 (새 노드 위치를 맥락에 맞게 배치)
    if (addedIds.length > 0) {
      cy.layout(DAGRE_LAYOUT).run();
    }
    publishTopologyTestHook();
  }

  $effect(() => {
    const _track = `${showTrafficMetrics}:${showProtocolObservations}:${showTcpHints}:${showServiceBackends}:${showConnectedOnly}:${selectedProtocols.join(',')}`;
    if (!cy || !currentData) return;
    const graph = buildGraph(currentData, nsFilter.active);
    visibleSummary = graph.summary;
    updateCy(graph.elements);
  });

  // ── fetch + 렌더 ───────────────────────────────────────────────
  async function load() {
    const initialLoad = !currentData;
    if (initialLoad) loading = true;
    loadError = '';
    try {
      const data = await fetchTopology(limit, nsFilter.active);
      currentData = data;
      const graph = buildGraph(data, nsFilter.active);
      visibleSummary = graph.summary;
      if (!cy) {
        initCy(graph.elements);
      } else {
        updateCy(graph.elements);
      }
    } catch (err) {
      console.error('topology fetch error:', err);
      loadError = '토폴로지 API를 불러올 수 없습니다.';
      if (!currentData) visibleSummary = emptyTopologySummary();
    } finally {
      if (initialLoad) loading = false;
    }
  }

  // 전역 namespace 필터 변경 시 cy 전체 재생성 + 재fetch
  let prevNs = '';
  $effect(() => {
    const ns = nsFilter.active;
    if (ns !== prevNs) {
      prevNs = ns;
      if (cy) {
        cy.destroy();
        cy = null;
        layoutDone = false;
      }
      load();
    }
  });

  onMount(() => {
    load();
    pollTimer = setInterval(load, 10000);
  });

  onDestroy(() => {
    clearInterval(pollTimer);
    clearInterval(autoLayoutTimer);
    clearInterval(countdownTimer);
    cy?.destroy();
    if (topologyTestHookEnabled()) delete window.__nefiTopologyTest;
  });
</script>

<div class="page">
  <div class="controls">
    <AgentStatusBadge />
    {#if nsFilter.active}
      <div class="ns-badge">{nsFilter.active}</div>
    {/if}
    <label>
      이벤트 수
      <input type="number" bind:value={limit} min="100" max="50000" style="width:100px" />
    </label>

    <div class="divider"></div>

    <!-- 즉시 정렬 -->
    <button class="btn-layout" onclick={runLayout} title="노드 간격을 균등하게 재배치합니다">
      ⬡ 즉시 정렬
    </button>

    <!-- 자동 정렬 -->
    <div class="auto-layout">
      <label class="toggle-label">
        <input type="checkbox" bind:checked={autoLayout} />
        자동 정렬
      </label>
      {#if autoLayout}
        <label class="inline-label">
          매
          <input
            type="number"
            bind:value={autoLayoutMin}
            min="1"
            max="60"
            style="width:52px;text-align:center"
            onchange={() => { resetCountdown(); }}
          />
          분
        </label>
        <span class="countdown">({formatCountdown(nextLayoutIn)} 후)</span>
      {/if}
    </div>

    <div class="divider"></div>

    <div class="edge-filters" aria-label="엣지 표시 필터">
      <label class="toggle-label" title="실제 trace/metric 이벤트에서 집계된 엣지를 표시합니다">
        <input type="checkbox" bind:checked={showTrafficMetrics} />
        Metrics
      </label>
      <label class="toggle-label" title="성공·실패가 확인되지 않은 프로토콜 관측 관계를 표시합니다">
        <input type="checkbox" bind:checked={showProtocolObservations} />
        Observations
      </label>
      <label class="toggle-label" title="TCP 연결 힌트만 있는 엣지를 표시합니다">
        <input type="checkbox" bind:checked={showTcpHints} />
        TCP-only
      </label>
      <label class="toggle-label" title="관측된 Service와 selector backend 관계를 표시합니다">
        <input type="checkbox" bind:checked={showServiceBackends} />
        Service backends
      </label>
      <label class="toggle-label" title="현재 표시 중인 엣지에 연결된 노드만 표시합니다">
        <input type="checkbox" bind:checked={showConnectedOnly} />
        Connected only
      </label>
    </div>

    <div class="protocol-filters" aria-label="프로토콜 필터">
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

    <div class="graph-summary" aria-label="표시 중인 토폴로지 요약" data-testid="topology-summary">
      <span><strong>{visibleSummary.nodes}</strong> nodes</span>
      <span><strong>{visibleSummary.edges}</strong> edges</span>
      <span><strong>{visibleSummary.trafficMetricEdges}</strong> metrics</span>
      <span><strong>{visibleSummary.protocolObservationEdges}</strong> observations</span>
      <span><strong>{visibleSummary.tcpOnlyEdges}</strong> TCP-only</span>
      <span><strong>{visibleSummary.serviceBackendEdges}</strong> service backend</span>
      {#if showConnectedOnly && visibleSummary.hiddenNodes > 0}
        <span><strong>{visibleSummary.hiddenNodes}</strong> hidden</span>
      {/if}
      {#if loadError && currentData}
        <span class="summary-error">갱신 실패</span>
      {/if}
    </div>

    <div class="divider"></div>

    <button onclick={load}>새로고침</button>
    <button onclick={() => cy?.fit()}>화면 맞춤</button>
  </div>

  <div class="cy-wrap">
    <div bind:this={container} class="cy"></div>

    {#if loading}
      <div class="graph-state">
        <div class="graph-state-title">토폴로지 로딩 중</div>
        <div class="graph-state-desc">agent 이벤트와 Kubernetes metadata를 불러오는 중입니다.</div>
      </div>
    {:else if loadError && !currentData}
      <div class="graph-state error">
        <div class="graph-state-title">토폴로지를 불러올 수 없습니다</div>
        <div class="graph-state-desc">{loadError}</div>
      </div>
    {:else if currentData && visibleSummary.nodes === 0}
      <div class="graph-state">
        <div class="graph-state-title">표시할 토폴로지가 없습니다</div>
        <div class="graph-state-desc">현재 namespace와 edge filter 조합에 맞는 node 또는 edge가 없습니다.</div>
      </div>
    {/if}

    {#if panel.visible}
      <div class="edge-panel" data-testid="topology-edge-panel">
        <button class="panel-close" onclick={() => { cy?.$(':selected').unselect(); panel = { ...panel, visible: false }; }}>✕</button>
        <div class="panel-title">
          <span class="node-id">{panel.src}</span>
          <span class="arrow">→</span>
          <span class="node-id">{panel.dst}</span>
        </div>
        {#if panel.edge}
          {@const panelDisplay = edgePanelDisplayFor(panel.edge)}
          {@const metricState = panelDisplay.metricState}
          <div class="edge-meta">
            {#each edgeProtocols(panel.edge) as protocol}
              <span class="edge-chip proto">{protocolDisplayLabel(protocol)}</span>
            {/each}
            {#each edgeSources(panel.edge) as source}
              <span class="edge-chip source">{observedLabel(source)}</span>
            {/each}
            <span class="edge-chip kind">{edgeKindLabel(panel.edge)}</span>
            <span class={`edge-chip metric-state ${metricState}`}>{edgeMetricStateLabel(panel.edge)}</span>
            {#if panelDisplay.showSemanticCount}
              <span class="edge-chip count">{panel.edge.semantic_count || 0} semantic</span>
            {/if}
            {#if panelDisplay.showMethodCount}
              <span class="edge-chip count">{methodCountText(panel.edge)} {edgeSummaryLabels(panel.edge).count}</span>
            {/if}
            {#if panelDisplay.showTCPHintCount}
              <span class="edge-chip count">{panel.edge.tcp_hint_count || 0} TCP</span>
            {/if}
          </div>
          <div class="edge-detail-grid">
            <div><span>Source</span><strong>{endpointTypeLabel(panel.edge.source_type)}</strong></div>
            <div><span>Target</span><strong>{endpointTypeLabel(panel.edge.target_type)}</strong></div>
            <div><span>Observed</span><strong>{edgeSourceText(panel.edge)}</strong></div>
            {#if panelDisplay.showRelation}
              <div><span>Relation</span><strong>selector backend</strong></div>
            {/if}
            {#if panelDisplay.showProtocol}
              <div><span>Protocol</span><strong>{edgeProtocolText(panel.edge)}</strong></div>
            {/if}
            {#if panelDisplay.showTrafficCounters}
              <div><span>Total</span><strong>{panel.edge.total || 0}</strong></div>
              <div><span>Success</span><strong>{panel.edge.success || 0}</strong></div>
              <div><span>Error</span><strong>{panel.edge.error || 0}</strong></div>
              <div><span>Success rate</span><strong>{(panel.edge.success_rate || 0).toFixed(1)}%</strong></div>
            {/if}
            {#if panelDisplay.showSemanticCount}
              <div><span>Semantic</span><strong>{panel.edge.semantic_count || 0}</strong></div>
            {/if}
            {#if panelDisplay.showObservedCount}
              <div data-testid="observation-count"><span>Observations (unconfirmed)</span><strong>{edgeObservationCount(panel.edge, selectedProtocols)}</strong></div>
            {/if}
            {#if panelDisplay.showMethodCount}
              <div><span>{edgeSummaryLabels(panel.edge).countTitle}</span><strong>{methodCountText(panel.edge)}</strong></div>
            {/if}
            {#if panelDisplay.showTCPHintCount}
              <div><span>TCP hints</span><strong>{panel.edge.tcp_hint_count || 0}</strong></div>
            {/if}
            {#if panelDisplay.showLastSeen}
              <div><span>Last seen</span><strong>{panel.edge.last_seen ? fmtTime(panel.edge.last_seen) : '—'}</strong></div>
            {/if}
          </div>
          {#if panelDisplay.showObservedCount}
            <div class="method-section" data-testid="observation-summary">
              <div class="chart-title">관측 Operation / Resource · 결과 미확인</div>
              {#if panel.edge.observation_summaries_truncated}
                <div class="edge-note">상세는 edge당 최대 {panel.edge.observation_summary_limit}개입니다. 전체 관측 수는 생략하지 않습니다.</div>
              {/if}
              {#each edgeObservationSummaries(panel.edge, selectedProtocols) as observation}
                <div class="method-row">
                  <div class="method-main">
                    <span class="method-proto">{protocolDisplayLabel(observation.protocol)}</span>
                    <span class="method-name">{observation.operation}</span>
                    <span class="method-path" title={observation.resource}>{observation.resource}</span>
                  </div>
                  <div class="method-meta">{observation.count} observations</div>
                </div>
              {/each}
            </div>
          {/if}
          {#if panelDisplay.showMethodTruncation}
            <div class="edge-note">{edgeSummaryLabels(panel.edge).cap} total, success, error는 전체 semantic event 기준입니다.</div>
          {/if}
        {/if}

        {#if panel.loading}
          <div class="panel-loading">로딩 중...</div>
        {:else if !edgeCanFetchLatency(panel.edge)}
          <div class="edge-state">
            <div class="edge-state-title">{edgeStateTitle(panel.edge)}</div>
            <div class="edge-state-desc">{edgeStateDescription(panel.edge)}</div>
          </div>
        {:else if !panel.data}
          <div class="panel-loading">데이터를 불러올 수 없습니다.</div>
        {:else}
          {@const d = panel.data}
          {@const chart = buildChartPath(d.timeseries)}

          <div class="stat-row">
            <div class="stat"><span class="lbl">평균</span><span class="val">{d.avg_latency_ms > 0 ? fmtMs(d.avg_latency_ms) + ' ms' : '—'}</span></div>
            <div class="stat"><span class="lbl">P50</span><span class="val {d.p50_ms > 200 ? 'red' : d.p50_ms > 50 ? 'yellow' : 'green'}">{d.p50_ms > 0 ? fmtMs(d.p50_ms) + ' ms' : '—'}</span></div>
            <div class="stat"><span class="lbl">P95</span><span class="val {d.p95_ms > 200 ? 'red' : d.p95_ms > 50 ? 'yellow' : 'green'}">{d.p95_ms > 0 ? fmtMs(d.p95_ms) + ' ms' : '—'}</span></div>
            <div class="stat"><span class="lbl">P99</span><span class="val {d.p99_ms > 200 ? 'red' : d.p99_ms > 50 ? 'yellow' : 'green'}">{d.p99_ms > 0 ? fmtMs(d.p99_ms) + ' ms' : '—'}</span></div>
            <div class="stat"><span class="lbl">샘플</span><span class="val muted">{sampleCountText(d)}</span></div>
            <div class="stat"><span class="lbl">매칭</span><span class="val muted">{d.matched_events}</span></div>
          </div>

          {#if d.samples_truncated}
            <div class="edge-note">레이턴시 percentile은 최신 {d.sample_limit}개 sample 기준입니다. 매칭 이벤트 수와 summary count는 스캔된 window 전체 기준입니다.</div>
          {/if}

          {#if d.methods && d.methods.length > 0}
            {@const summaryLabels = methodSummaryLabels(d.methods)}
            <div class="method-section">
              <div class="chart-title">{summaryLabels.section}{d.method_summaries_truncated ? ` · top ${d.method_summary_limit}/${d.method_summary_count}` : ''}</div>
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
            <div class="chart-title">평균 레이턴시 (ms)</div>
            <svg viewBox={`0 0 ${CHART.w} ${CHART.h}`} class="chart">
              <!-- y축 그리드 + 눈금 -->
              {#each chart.yTicks as tick}
                <line x1={CHART.pl} y1={tick.y} x2={CHART.w - CHART.pr} y2={tick.y} class="grid-line" />
                <text x={CHART.pl - 4} y={tick.y + 4} class="axis-label" text-anchor="end">{fmtMs(tick.v)}</text>
              {/each}

              <!-- x축 눈금 -->
              {#each chart.xTicks as tick}
                <text x={tick.x} y={CHART.h - 6} class="axis-label" text-anchor="middle">{fmtTime(tick.t).slice(-8)}</text>
              {/each}

              <!-- 라인 -->
              <path d={chart.path} class="chart-line" />

              <!-- 축 -->
              <line x1={CHART.pl} y1={CHART.pt} x2={CHART.pl} y2={CHART.h - CHART.pb} class="axis" />
              <line x1={CHART.pl} y1={CHART.h - CHART.pb} x2={CHART.w - CHART.pr} y2={CHART.h - CHART.pb} class="axis" />
            </svg>
          {:else}
            <div class="panel-loading" style="font-size:11px;margin-top:12px">시계열 데이터 없음 (트래픽 대기 중)</div>
          {/if}
        {/if}
      </div>
    {/if}
  </div>

  <div class="legend">
    <span><span class="dot" style="background:#4ade80"></span>성공률 ≥ 95%</span>
    <span><span class="dot" style="background:#facc15"></span>성공률 80~95%</span>
    <span><span class="dot" style="background:#f87171"></span>성공률 &lt; 80%</span>
    <span><span class="dash"></span>TCP-only</span>
    <span><span class="dot" style="background:#22d3ee"></span>protocol observation · 결과 미확인</span>
    <span><span class="backend-dash"></span>service backend</span>
    <span><span class="node-key workload"></span>workload</span>
    <span><span class="node-key node"></span>node</span>
    <span><span class="node-key service"></span>service</span>
    <span><span class="node-key loopback"></span>loopback</span>
    <span><span class="node-key external-ip"></span>external IP</span>
    <span><span class="node-key external"></span>external</span>
  </div>
</div>

{#if tooltip.visible}
  <div class="tooltip" style="left:{tooltip.x}px;top:{tooltip.y}px">
    {@html tooltip.html}
  </div>
{/if}

<style>
  .page {
    display: flex;
    flex-direction: column;
    height: 100%;
  }

  .ns-badge {
    font-size: 12px;
    padding: 4px 10px;
    border-radius: 99px;
    font-weight: 500;
    background: var(--c-accent-bg, #1e1b4b);
    color: var(--c-accent-text, #a5b4fc);
    align-self: flex-end;
    margin-bottom: 2px;
    max-width: 180px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .controls {
    display: flex;
    align-items: flex-end;
    gap: 12px;
    padding: 14px 32px;
    border-bottom: 1px solid #1e293b;
    flex-shrink: 0;
    flex-wrap: wrap;
  }

  label {
    font-size: 12px;
    color: #94a3b8;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }

  input[type="number"] {
    background: #1e293b;
    border: 1px solid #334155;
    color: #e2e8f0;
    border-radius: 6px;
    padding: 6px 10px;
    font-size: 13px;
    outline: none;
    width: 150px;
  }
  input[type="number"]:focus { border-color: #6366f1; }

  .divider {
    width: 1px;
    height: 28px;
    background: #1e293b;
    align-self: flex-end;
    margin: 0 4px;
  }

  button {
    padding: 6px 14px;
    border-radius: 6px;
    border: 1px solid #334155;
    background: #1e293b;
    color: #e2e8f0;
    font-size: 13px;
    cursor: pointer;
    align-self: flex-end;
  }
  button:hover { background: #334155; }

  .btn-layout {
    padding: 6px 14px;
    border-radius: 6px;
    border: 1px solid #4f46e5;
    background: #1e1b4b;
    color: #a5b4fc;
    font-size: 13px;
    cursor: pointer;
    align-self: flex-end;
    font-weight: 500;
  }
  .btn-layout:hover { background: #312e81; }

  .auto-layout {
    display: flex;
    align-items: center;
    gap: 8px;
    align-self: flex-end;
    padding-bottom: 2px;
  }

  .edge-filters {
    display: flex;
    align-items: center;
    gap: 10px;
    align-self: flex-end;
    padding-bottom: 2px;
    flex-wrap: wrap;
  }

  .protocol-filters {
    display: flex;
    align-items: center;
    gap: 6px;
    align-self: flex-end;
    flex-wrap: wrap;
    max-width: min(720px, 100%);
    padding-bottom: 1px;
  }
  .protocol-filters label {
    display: inline-flex;
    flex-direction: row;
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
  .protocol-filters label.selected {
    border-color: #6366f1;
    background: #1e1b4b;
    color: #c4b5fd;
  }
  .protocol-filters input[type="checkbox"] {
    width: 13px;
    height: 13px;
    accent-color: #6366f1;
    cursor: pointer;
  }
  .filter-clear {
    min-height: 28px;
    padding: 4px 9px;
    font-size: 12px;
    align-self: center;
  }

  .graph-summary {
    display: flex;
    align-items: center;
    gap: 8px;
    align-self: flex-end;
    padding-bottom: 2px;
    flex-wrap: wrap;
    color: #64748b;
    font-size: 12px;
  }
  .graph-summary span {
    display: inline-flex;
    align-items: baseline;
    gap: 4px;
    padding: 3px 7px;
    border: 1px solid #1e293b;
    border-radius: 6px;
    background: #0f172a;
    white-space: nowrap;
  }
  .graph-summary strong {
    color: #e2e8f0;
    font-size: 13px;
  }
  .graph-summary .summary-error {
    color: #fca5a5;
    border-color: #7f1d1d;
    background: #2f1111;
  }

  .toggle-label {
    display: flex;
    flex-direction: row;
    align-items: center;
    gap: 6px;
    font-size: 13px;
    color: #94a3b8;
    cursor: pointer;
    white-space: nowrap;
  }
  .toggle-label input[type="checkbox"] {
    width: 14px;
    height: 14px;
    accent-color: #6366f1;
    cursor: pointer;
  }

  .inline-label {
    display: flex;
    flex-direction: row;
    align-items: center;
    gap: 4px;
    font-size: 13px;
    color: #94a3b8;
  }

  .countdown {
    font-size: 12px;
    color: #6366f1;
    white-space: nowrap;
  }

  .cy-wrap { flex: 1; overflow: hidden; position: relative; }
  .cy { width: 100%; height: 100%; }

  .graph-state {
    position: absolute;
    left: 50%;
    top: 50%;
    transform: translate(-50%, -50%);
    width: min(360px, calc(100% - 40px));
    border: 1px solid #1e293b;
    border-radius: 8px;
    background: rgba(15, 23, 42, 0.94);
    padding: 18px 20px;
    text-align: center;
    box-shadow: 0 10px 28px rgba(0,0,0,0.35);
    z-index: 8;
  }
  .graph-state.error {
    border-color: #7f1d1d;
    background: rgba(47, 17, 17, 0.94);
  }
  .graph-state-title {
    color: #e2e8f0;
    font-size: 14px;
    font-weight: 700;
    margin-bottom: 6px;
  }
  .graph-state-desc {
    color: #94a3b8;
    font-size: 12px;
    line-height: 1.5;
  }

  /* ── 엣지 레이턴시 패널 ── */
  .edge-panel {
    position: absolute;
    top: 12px;
    right: 12px;
    box-sizing: border-box;
    width: min(396px, calc(100% - 24px));
    max-height: calc(100% - 24px);
    overflow-y: auto;
    background: #0f1117;
    border: 1px solid #334155;
    border-radius: 10px;
    padding: 16px;
    z-index: 10;
    box-shadow: 0 4px 24px rgba(0,0,0,0.5);
  }

  .panel-close {
    position: absolute;
    top: 10px;
    right: 12px;
    background: transparent;
    border: none;
    color: #475569;
    font-size: 14px;
    cursor: pointer;
    padding: 2px 6px;
    border-radius: 4px;
    line-height: 1;
  }
  .panel-close:hover { color: #e2e8f0; background: #1e293b; }

  .panel-title {
    font-size: 12px;
    color: #94a3b8;
    margin-bottom: 12px;
    padding-right: 20px;
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .node-id {
    font-family: monospace;
    color: #a5b4fc;
    font-size: 11px;
    background: #1e1b4b;
    padding: 2px 6px;
    border-radius: 4px;
    max-width: 140px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .arrow { color: #475569; font-size: 14px; }

  .edge-meta {
    display: flex;
    flex-wrap: wrap;
    gap: 5px;
    margin: -4px 20px 12px 0;
  }
  .edge-chip {
    display: inline-flex;
    align-items: center;
    max-width: 100%;
    min-height: 20px;
    padding: 2px 6px;
    border-radius: 5px;
    font-size: 10px;
    line-height: 1.4;
    white-space: nowrap;
  }
  .edge-chip.proto {
    color: #67e8f9;
    border: 1px solid #155e75;
    background: #083344;
  }
  .edge-chip.source {
    color: #c4b5fd;
    border: 1px solid #4c1d95;
    background: #1e1b4b;
  }
  .edge-chip.kind {
    color: #fde68a;
    border: 1px solid #92400e;
    background: #2b1d07;
  }
  .edge-chip.count {
    color: #94a3b8;
    border: 1px solid #334155;
    background: #111827;
  }
  .edge-chip.metric-state.semantic_metric {
    color: #bbf7d0;
    border: 1px solid #166534;
    background: #052e16;
  }
  .edge-chip.metric-state.tcp_only {
    color: #e2e8f0;
    border: 1px solid #475569;
    background: #111827;
  }
  .edge-chip.metric-state.protocol_only {
    color: #67e8f9;
    border: 1px solid #155e75;
    background: #083344;
  }
  .edge-chip.metric-state.metadata_only {
    color: #fef3c7;
    border: 1px solid #92400e;
    background: #2b1d07;
  }

  .edge-detail-grid {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 6px;
    margin: 0 0 14px;
  }
  .edge-detail-grid div {
    min-width: 0;
    background: #111827;
    border: 1px solid #1e293b;
    border-radius: 6px;
    padding: 7px 8px;
  }
  .edge-detail-grid span {
    display: block;
    color: #64748b;
    font-size: 10px;
    margin-bottom: 3px;
  }
  .edge-detail-grid strong {
    display: block;
    min-width: 0;
    color: #e2e8f0;
    font-size: 11px;
    font-weight: 700;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .edge-state {
    border: 1px solid #1e293b;
    border-radius: 6px;
    background: #111827;
    padding: 12px;
    color: #94a3b8;
  }
  .edge-state-title {
    color: #e2e8f0;
    font-size: 13px;
    font-weight: 700;
    margin-bottom: 6px;
  }
  .edge-state-desc {
    font-size: 12px;
    line-height: 1.55;
  }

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

  .stat-row {
    display: flex;
    gap: 8px;
    margin-bottom: 14px;
    flex-wrap: wrap;
  }
  .stat {
    background: #1e293b;
    border-radius: 6px;
    padding: 7px 10px;
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 72px;
  }
  .stat .lbl { font-size: 10px; color: #64748b; }
  .stat .val { font-size: 15px; font-weight: 700; color: #e2e8f0; }
  .stat .val.green  { color: #4ade80; }
  .stat .val.yellow { color: #facc15; }
  .stat .val.red    { color: #f87171; }
  .stat .val.muted  { color: #64748b; font-size: 13px; font-weight: 400; }

  .panel-loading {
    color: #475569;
    font-size: 13px;
    text-align: center;
    padding: 20px 0;
  }

  .chart-title {
    font-size: 10px;
    color: #475569;
    margin-bottom: 4px;
  }

  .method-section {
    margin-bottom: 14px;
  }
  .method-list {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .method-row {
    background: #111827;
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

  /* SVG 차트 */
  .chart {
    display: block;
    width: 100%;
    height: auto;
  }
  .chart-line {
    fill: none;
    stroke: #6366f1;
    stroke-width: 1.5;
    stroke-linejoin: round;
    stroke-linecap: round;
  }
  .grid-line { stroke: #1e293b; stroke-width: 1; }
  .axis      { stroke: #334155; stroke-width: 1; }
  .axis-label { fill: #475569; font-size: 9px; font-family: monospace; }

  .legend {
    padding: 10px 32px;
    font-size: 11px;
    color: #475569;
    flex-shrink: 0;
    border-top: 1px solid #1e293b;
    display: flex;
    flex-wrap: wrap;
    gap: 8px 16px;
  }
  .legend span { margin-right: 0; }
  .dot { display: inline-block; width: 8px; height: 8px; border-radius: 50%; margin-right: 4px; }
  .dash {
    display: inline-block;
    width: 18px;
    height: 0;
    border-top: 2px dashed #94a3b8;
    margin-right: 4px;
    vertical-align: middle;
  }
  .backend-dash {
    display: inline-block;
    width: 18px;
    height: 0;
    border-top: 2px dotted #f59e0b;
    margin-right: 4px;
    vertical-align: middle;
  }
  .node-key {
    display: inline-block;
    width: 9px;
    height: 9px;
    margin-right: 4px;
    vertical-align: -1px;
    border: 1px solid transparent;
  }
  .node-key.workload {
    border-radius: 50%;
    background: var(--c-node, #6366f1);
    border-color: var(--c-node-border, #4f46e5);
  }
  .node-key.node {
    background: #38bdf8;
    border-color: #0e7490;
    clip-path: polygon(25% 0, 75% 0, 100% 50%, 75% 100%, 25% 100%, 0 50%);
  }
  .node-key.service {
    width: 12px;
    border-radius: 2px;
    background: #f59e0b;
    border-color: #b45309;
  }
  .node-key.loopback {
    width: 12px;
    border-radius: 1px 50% 50% 1px;
    background: #2dd4bf;
    border-color: #0f766e;
  }
  .node-key.external-ip {
    background: #a78bfa;
    border-color: #7c3aed;
    transform: rotate(45deg);
  }
  .node-key.external {
    background: #94a3b8;
    border-color: #475569;
    clip-path: polygon(50% 100%, 0 0, 50% 24%, 100% 0);
  }

  .tooltip {
    position: fixed;
    background: #1e293b;
    border: 1px solid #334155;
    border-radius: 8px;
    padding: 10px 14px;
    font-size: 12px;
    color: #e2e8f0;
    pointer-events: none;
    z-index: 100;
    line-height: 1.8;
  }

  :global(.tooltip .lbl) { color: #64748b; margin-right: 6px; }
  :global(.tooltip .green) { color: #4ade80; }
  :global(.tooltip .red)   { color: #f87171; }
  :global(.tooltip .yellow){ color: #facc15; }

  @media (max-width: 720px) {
    .controls {
      padding: 10px 12px;
      gap: 8px;
      align-items: center;
    }
    .divider {
      display: none;
    }
    .graph-summary {
      width: 100%;
      order: 10;
    }
    .legend {
      padding: 8px 12px;
      gap: 6px 10px;
    }
  }

  @media (max-width: 420px) {
    .edge-panel {
      left: 8px;
      right: 8px;
      top: 8px;
      width: auto;
      max-height: calc(100% - 16px);
      padding: 14px;
    }
    .edge-detail-grid {
      grid-template-columns: 1fr;
    }
    .node-id {
      max-width: 118px;
    }
    .stat {
      min-width: calc(50% - 4px);
      box-sizing: border-box;
    }
  }
</style>
