<script>
  import { onMount, onDestroy } from 'svelte';
  import AgentStatusBadge from '../components/AgentStatusBadge.svelte';
  import { fetchTopology, fetchEdgeLatency } from '../api/client.js';
  import { settings } from '../lib/settings.svelte.js';
  import { THEMES } from '../lib/themes.js';
  import { nsFilter } from '../lib/ns.svelte.js';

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
  let showTcpHints = $state(true);
  let showServiceBackends = $state(true);
  let showConnectedOnly = $state(false);
  let visibleSummary = $state({
    nodes: 0,
    edges: 0,
    trafficMetricEdges: 0,
    tcpHintEdges: 0,
    serviceBackendEdges: 0,
    hiddenNodes: 0,
  });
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
    const counts = method?.status_counts ?? [];
    if (!counts.length) return '—';
    return counts.map(s => `${s.status}:${s.count}`).join(' ');
  }

  // ── 엣지 레이턴시 패널 열기 ───────────────────────────────────
  async function openEdgePanel(src, dst, edge = null) {
    const shouldFetchLatency = edgeCanFetchLatency(edge);
    panel = { visible: true, loading: shouldFetchLatency, data: null, src, dst, edge };
    if (!shouldFetchLatency) return;

    try {
      const data = await fetchEdgeLatency(src, dst, 300);
      panel = { ...panel, loading: false, data };
    } catch {
      panel = { ...panel, loading: false };
    }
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
        selector: 'edge[observed_by = "conn_hint"]',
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
          'opacity':              0.5,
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

  // ── 색상 ───────────────────────────────────────────────────────
  function rateColor(rate) {
    if (rate == null) return '#94a3b8';
    if (rate >= 95) return '#4ade80';
    if (rate >= 80) return '#facc15';
    return '#f87171';
  }

  function edgeColor(edge, observedOnly, kind = edge.kind) {
    if (kind === 'service_backend') return '#64748b';
    return observedOnly ? '#94a3b8' : rateColor(edge.success_rate);
  }

  function edgeObservedBy(edge) {
    return edge.observed_by || ((edge.total || 0) === 0 ? 'conn_hint' : 'metrics');
  }

  function edgeObservedOnly(edge) {
    if (typeof edge.observed_only === 'boolean') return edge.observed_only;
    return edgeObservedBy(edge) === 'conn_hint' && (edge.total || 0) === 0;
  }

  function edgeKind(edge) {
    if (edge.kind) return edge.kind;
    if (edgeObservedBy(edge) === 'conn_hint') return 'tcp_hint';
    return 'traffic_metric';
  }

  function edgeCanFetchLatency(edge) {
    if (!edge) return false;
    if (edgeKind(edge) === 'service_backend') return false;
    if (edgeObservedOnly(edge)) return false;
    return !!edge.has_semantic_metrics || (edge.total || 0) > 0;
  }

  function edgeKindLabel(edge) {
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') return 'Service backend';
    if (kind === 'tcp_hint') return 'TCP hint';
    return 'Traffic metric';
  }

  function edgeStateTitle(edge) {
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') return 'Service backend inferred';
    if (kind === 'tcp_hint') return 'TCP connection observed';
    return 'No latency samples';
  }

  function edgeStateDescription(edge) {
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') {
      return 'Kubernetes Service selector와 관측된 backend workload를 연결한 metadata edge입니다. 요청 수나 레이턴시 metric은 아닙니다.';
    }
    if (kind === 'tcp_hint') {
      return 'ESTABLISHED socket에서 확인한 TCP 연결입니다. HTTP/gRPC method, status, latency metric은 아직 없습니다.';
    }
    return 'Semantic event는 있으나 현재 window에서 latency sample이 없습니다.';
  }

  function shouldShowEdge(edge) {
    const kind = edgeKind(edge);
    if (kind === 'service_backend') return showServiceBackends;
    if (kind === 'tcp_hint') return showTcpHints;
    return showTrafficMetrics;
  }

  function observedLabel(value) {
    if (value === 'both') return 'metrics + TCP hint';
    if (value === 'conn_hint') return 'TCP hint';
    if (value === 'service_backend') return 'service backend';
    return 'metrics';
  }

  function edgeProtocols(edge) {
    if (Array.isArray(edge?.protocols) && edge.protocols.length > 0) return edge.protocols;
    const kind = edgeKind(edge || {});
    if (kind === 'tcp_hint') return ['tcp'];
    return [];
  }

  function edgeSources(edge) {
    if (Array.isArray(edge?.observation_sources) && edge.observation_sources.length > 0) {
      return edge.observation_sources;
    }
    return [edgeObservedBy(edge || {})];
  }

  function edgeProtocolText(edge) {
    const protocols = edgeProtocols(edge);
    return protocols.length ? protocols.map(p => p.toUpperCase()).join(' + ') : '—';
  }

  function edgeSourceText(edge) {
    return edgeSources(edge).map(observedLabel).join(' + ');
  }

  function edgeGraphLabel(edge) {
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') return 'SVC';
    if (kind === 'tcp_hint') return 'TCP';
    const protocols = edgeProtocols(edge || {}).filter(p => p !== 'tcp').map(p => p.toUpperCase());
    if (protocols.length > 0) return protocols.join('+');
    return 'METRIC';
  }

  function edgeLabelStyle(edge) {
    const kind = edgeKind(edge || {});
    if (kind === 'service_backend') return { color: '#cbd5e1', bg: '#334155' };
    if (kind === 'tcp_hint') return { color: '#e2e8f0', bg: '#475569' };
    const protocols = edgeProtocols(edge || {});
    if (protocols.includes('grpc')) return { color: '#dbeafe', bg: '#1d4ed8' };
    if (protocols.includes('http')) return { color: '#dcfce7', bg: '#15803d' };
    return { color: '#e2e8f0', bg: '#334155' };
  }

  function endpointTypeLabel(value) {
    if (value === 'node') return 'node';
    if (value === 'service') return 'service';
    if (value === 'loopback') return 'loopback';
    if (value === 'external_ip') return 'external IP';
    if (value === 'external') return 'external';
    return 'workload';
  }

  function isLoopbackEndpoint(id) {
    return id === '::1' || id === '127.0.0.1' || /^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(id || '');
  }

  function inferEndpointType(id) {
    if (id?.startsWith('service/')) return 'service';
    if (id === 'default/kubernetes') return 'service';
    if (id?.startsWith('node/')) return 'node';
    if (isLoopbackEndpoint(id)) return 'loopback';
    if (/^\d{1,3}(\.\d{1,3}){3}$/.test(id)) return 'external_ip';
    return 'external';
  }

  function fallbackNode(id, endpointType) {
    return {
      id,
      namespace: '',
      workload: id,
      display_name: id,
      type: endpointType || inferEndpointType(id),
    };
  }

  function ensureEndpointNode(nodeMap, allNodeMap, id, endpointType) {
    if (!nodeMap[id]) {
      nodeMap[id] = allNodeMap[id] || fallbackNode(id, endpointType);
    }
  }

  function emptySummary() {
    return {
      nodes: 0,
      edges: 0,
      trafficMetricEdges: 0,
      tcpHintEdges: 0,
      serviceBackendEdges: 0,
      hiddenNodes: 0,
    };
  }

  // ── elements 빌드 ──────────────────────────────────────────────
  function buildGraph(data, nsFilter) {
    const filter = nsFilter.trim().toLowerCase();
    const allNodeMap = {};
    const nodeMap = {};

    (data.nodes || []).forEach(n => {
      allNodeMap[n.id] = n;
      if (filter && !n.namespace?.toLowerCase().includes(filter)) return;
      nodeMap[n.id] = n;
    });

    const edgeList = [];
    const connectedNodeIds = new Set();
    const summary = emptySummary();

    (data.edges || []).forEach(e => {
      if (!shouldShowEdge(e)) return;
      if (filter) {
        const srcOk = !!nodeMap[e.source];
        const dstOk = !!nodeMap[e.target];
        if (!srcOk && !dstOk) return;
      }
      ensureEndpointNode(nodeMap, allNodeMap, e.source, e.source_type);
      ensureEndpointNode(nodeMap, allNodeMap, e.target, e.target_type);
      connectedNodeIds.add(e.source);
      connectedNodeIds.add(e.target);
      edgeList.push(e);

      const kind = edgeKind(e);
      if (kind === 'service_backend') summary.serviceBackendEdges += 1;
      else if (kind === 'tcp_hint') summary.tcpHintEdges += 1;
      else summary.trafficMetricEdges += 1;
    });

    const nodesBeforePrune = Object.keys(nodeMap).length;
    if (showConnectedOnly) {
      Object.keys(nodeMap).forEach(id => {
        if (!connectedNodeIds.has(id)) delete nodeMap[id];
      });
    }

    const elements = [];
    Object.values(nodeMap).forEach(n => {
      elements.push({ data: { id: n.id, label: n.display_name || n.name || n.workload || n.id, namespace: n.namespace || '', type: n.type || 'workload' } });
    });
    edgeList.forEach(e => {
      const kind = edgeKind(e);
      const observed_by = edgeObservedBy(e);
      const observed_only = edgeObservedOnly(e);
      const labelStyle = edgeLabelStyle(e);
      elements.push({
        data: {
          id: e.id,
          source: e.source,
          target: e.target,
          total: e.total,
          success: e.success,
          error: e.error,
          success_rate: e.success_rate,
          avg_latency_ms: e.avg_latency_ms || 0,
          source_type: e.source_type || 'workload',
          target_type: e.target_type || 'workload',
          kind,
          observed_by,
          observed_only,
          observation_sources: e.observation_sources || [],
          protocols: edgeProtocols(e),
          has_semantic_metrics: !!e.has_semantic_metrics,
          semantic_count: e.semantic_count || 0,
          tcp_hint_count: e.tcp_hint_count || 0,
          method_count: e.method_count || 0,
          last_seen: e.last_seen || 0,
          label: edgeGraphLabel(e),
          label_color: labelStyle.color,
          label_bg: labelStyle.bg,
          color: edgeColor(e, observed_only, kind),
        },
      });
    });

    summary.nodes = Object.keys(nodeMap).length;
    summary.edges = edgeList.length;
    summary.hiddenNodes = Math.max(0, nodesBeforePrune - summary.nodes);
    return { elements, summary };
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
      tooltip = {
        visible: true,
        html: `<div><span class="lbl">Type</span> ${endpointTypeLabel(d.type)}</div><div><span class="lbl">Name</span> ${d.label}</div><div><span class="lbl">Namespace</span> ${d.namespace || '—'}</div>`,
        x: pos.clientX + 14,
        y: pos.clientY + 14,
      };
    });

    cy.on('mouseover', 'edge', (e) => {
      const d = e.target.data();
      const pos = e.originalEvent;
      const observed = `<div><span class="lbl">관측</span> ${edgeSourceText(d)}</div>`;
      const protocols = `<div><span class="lbl">프로토콜</span> ${edgeProtocolText(d)}</div>`;
      const counts = `<div><span class="lbl">카운트</span> semantic ${d.semantic_count || 0} / TCP ${d.tcp_hint_count || 0} / methods ${d.method_count || 0}</div>`;
      const lastSeen = d.last_seen
        ? `<div><span class="lbl">최근</span> ${fmtTime(d.last_seen)}</div>`
        : '';
      if (d.observed_only) {
        const state = d.kind === 'service_backend' ? 'Service selector backend' : 'TCP 연결만 관측';
        tooltip = {
          visible: true,
          html: `
            <div><span class="lbl">경로</span> ${d.source} → ${d.target}</div>
            ${observed}
            ${protocols}
            <div><span class="lbl">상태</span> ${state}</div>
            ${counts}
            ${lastSeen}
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
          ${counts}
          ${latency}
          ${lastSeen}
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
  }

  $effect(() => {
    const _track = `${showTrafficMetrics}:${showTcpHints}:${showServiceBackends}:${showConnectedOnly}`;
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
      if (!currentData) visibleSummary = emptySummary();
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
      <label class="toggle-label" title="TCP 연결 힌트만 있는 엣지를 표시합니다">
        <input type="checkbox" bind:checked={showTcpHints} />
        TCP hints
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

    <div class="graph-summary" aria-label="표시 중인 토폴로지 요약">
      <span><strong>{visibleSummary.nodes}</strong> nodes</span>
      <span><strong>{visibleSummary.edges}</strong> edges</span>
      <span><strong>{visibleSummary.trafficMetricEdges}</strong> metrics</span>
      <span><strong>{visibleSummary.tcpHintEdges}</strong> TCP</span>
      <span><strong>{visibleSummary.serviceBackendEdges}</strong> backend</span>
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
      <div class="edge-panel">
        <button class="panel-close" onclick={() => { cy?.$(':selected').unselect(); panel = { ...panel, visible: false }; }}>✕</button>
        <div class="panel-title">
          <span class="node-id">{panel.src}</span>
          <span class="arrow">→</span>
          <span class="node-id">{panel.dst}</span>
        </div>
        {#if panel.edge}
          <div class="edge-meta">
            {#each edgeProtocols(panel.edge) as protocol}
              <span class="edge-chip proto">{protocol.toUpperCase()}</span>
            {/each}
            {#each edgeSources(panel.edge) as source}
              <span class="edge-chip source">{observedLabel(source)}</span>
            {/each}
            <span class="edge-chip kind">{edgeKindLabel(panel.edge)}</span>
            <span class="edge-chip count">{panel.edge.semantic_count || 0} semantic</span>
            <span class="edge-chip count">{panel.edge.method_count || 0} methods</span>
            {#if (panel.edge.tcp_hint_count || 0) > 0}
              <span class="edge-chip count">{panel.edge.tcp_hint_count} TCP</span>
            {/if}
          </div>
          <div class="edge-detail-grid">
            <div><span>Source</span><strong>{endpointTypeLabel(panel.edge.source_type)}</strong></div>
            <div><span>Target</span><strong>{endpointTypeLabel(panel.edge.target_type)}</strong></div>
            <div><span>Protocol</span><strong>{edgeProtocolText(panel.edge)}</strong></div>
            <div><span>Observed</span><strong>{edgeSourceText(panel.edge)}</strong></div>
            <div><span>Semantic</span><strong>{panel.edge.semantic_count || 0}</strong></div>
            <div><span>TCP hints</span><strong>{panel.edge.tcp_hint_count || 0}</strong></div>
            <div><span>Methods</span><strong>{panel.edge.method_count || 0}</strong></div>
            <div><span>Last seen</span><strong>{panel.edge.last_seen ? fmtTime(panel.edge.last_seen) : '—'}</strong></div>
          </div>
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
            <div class="stat"><span class="lbl">P95</span><span class="val {d.p95_ms > 200 ? 'red' : d.p95_ms > 50 ? 'yellow' : 'green'}">{d.p95_ms > 0 ? fmtMs(d.p95_ms) + ' ms' : '—'}</span></div>
            <div class="stat"><span class="lbl">P99</span><span class="val {d.p99_ms > 200 ? 'red' : d.p99_ms > 50 ? 'yellow' : 'green'}">{d.p99_ms > 0 ? fmtMs(d.p99_ms) + ' ms' : '—'}</span></div>
            <div class="stat"><span class="lbl">샘플</span><span class="val muted">{d.sample_count}</span></div>
            <div class="stat"><span class="lbl">매칭</span><span class="val muted">{d.matched_events}</span></div>
          </div>

          {#if d.methods && d.methods.length > 0}
            <div class="method-section">
              <div class="chart-title">Method / Path</div>
              <div class="method-list">
                {#each d.methods as m}
                  <div class="method-row">
                    <div class="method-main">
                      <span class="method-proto">{m.protocol}</span>
                      <span class="method-name">{m.method}</span>
                      <span class="method-path" title={m.path}>{m.path || '—'}</span>
                    </div>
                    <div class="method-meta">
                      <span>{m.total} req</span>
                      <span class={m.error > 0 ? 'red' : 'green'}>{Math.round(m.success_rate)}%</span>
                      <span>{m.avg_latency_ms > 0 ? fmtMs(m.avg_latency_ms) + ' ms' : '—'}</span>
                      <span class="status-counts">{statusText(m)}</span>
                    </div>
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
    <span><span class="dash"></span>TCP hint only</span>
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
    border-top: 2px dotted #64748b;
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
