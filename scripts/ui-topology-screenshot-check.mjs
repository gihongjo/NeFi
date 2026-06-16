import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import http from 'node:http';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');
const requireFromUI = createRequire(path.join(repoRoot, 'ui', 'package.json'));
const distDir = path.join(repoRoot, 'web', 'dist');
const outputPath = process.env.NEFI_TOPOLOGY_SCREENSHOT || '/private/tmp/nefi-topology-ir008.png';
const port = Number.parseInt(process.env.NEFI_TOPOLOGY_SCREENSHOT_PORT || '0', 10);
const serveOnly = process.env.NEFI_TOPOLOGY_SCREENSHOT_SERVE_ONLY === '1';
const browserChannel = process.env.NEFI_TOPOLOGY_SCREENSHOT_CHANNEL || '';
const browserExecutablePath = process.env.NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH || '';
const singleProcessLaunch = process.env.NEFI_TOPOLOGY_SCREENSHOT_SINGLE_PROCESS === '1';
const now = Math.floor(Date.now() / 1000);

const topology = {
  nodes: [
    { id: 'nefi-demo/client', namespace: 'nefi-demo', display_name: 'client', type: 'workload', workload_kind: 'Deployment' },
    { id: 'nefi-demo/server', namespace: 'nefi-demo', display_name: 'server', type: 'workload', workload_kind: 'Deployment' },
    { id: 'service/nefi-demo/server', namespace: 'nefi-demo', display_name: 'server', type: 'service' },
    { id: '10.0.0.15', namespace: '', display_name: '10.0.0.15', type: 'external_ip' },
  ],
  edges: [
    {
      id: 'nefi-demo/client->nefi-demo/server',
      source: 'nefi-demo/client',
      target: 'nefi-demo/server',
      source_type: 'workload',
      target_type: 'workload',
      kind: 'traffic_metric',
      observed_by: 'both',
      observation_sources: ['metrics', 'conn_hint'],
      protocols: ['http', 'tcp'],
      has_semantic_metrics: true,
      semantic_count: 12,
      tcp_hint_count: 1,
      method_count: 2,
      method_key_limit: 64,
      method_keys_truncated: true,
      total: 12,
      success: 12,
      error: 0,
      success_rate: 100,
      avg_latency_ms: 4.2,
      last_seen: now,
    },
    {
      id: 'nefi-demo/client->10.0.0.15',
      source: 'nefi-demo/client',
      target: '10.0.0.15',
      source_type: 'workload',
      target_type: 'external_ip',
      kind: 'tcp_hint',
      observed_by: 'conn_hint',
      observation_sources: ['conn_hint'],
      protocols: ['tcp'],
      observed_only: true,
      has_semantic_metrics: false,
      semantic_count: 0,
      tcp_hint_count: 1,
      method_count: 0,
      total: 0,
      success: 0,
      error: 0,
      success_rate: 0,
      avg_latency_ms: 0,
      last_seen: now,
    },
    {
      id: 'service/nefi-demo/server->nefi-demo/server',
      source: 'service/nefi-demo/server',
      target: 'nefi-demo/server',
      source_type: 'service',
      target_type: 'workload',
      kind: 'service_backend',
      observed_by: 'service_backend',
      observation_sources: ['service_backend'],
      observed_only: true,
      has_semantic_metrics: false,
      semantic_count: 0,
      tcp_hint_count: 0,
      method_count: 0,
      total: 0,
      success: 0,
      error: 0,
      success_rate: 0,
      avg_latency_ms: 0,
    },
  ],
};

const latency = {
  avg_latency_ms: 4.2,
  p95_ms: 7.1,
  p99_ms: 9.3,
  sample_count: 12,
  sample_limit: 1000,
  total_latency_samples: 12,
  samples_truncated: false,
  matched_events: 12,
  timeseries: [
    { t: now - 2, avg_ms: 4.0 },
    { t: now - 1, avg_ms: 4.2 },
    { t: now, avg_ms: 4.8 },
  ],
  methods: [
    {
      protocol: 'http',
      method: 'GET',
      path: '/api',
      total: 12,
      success: 12,
      error: 0,
      success_rate: 100,
      avg_latency_ms: 4.2,
      status_counts: [{ status: 200, count: 12 }],
    },
  ],
};

function sendJSON(res, value) {
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify(value));
}

async function sendFile(res, urlPath) {
  const cleanPath = urlPath === '/' ? '/index.html' : decodeURIComponent(urlPath);
  const target = path.normalize(path.join(distDir, cleanPath));
  if (!target.startsWith(distDir)) {
    res.writeHead(403);
    res.end('forbidden');
    return;
  }
  try {
    const data = await fs.readFile(target);
    const ext = path.extname(target);
    const type = ext === '.js' ? 'text/javascript' : ext === '.css' ? 'text/css' : ext === '.html' ? 'text/html' : 'application/octet-stream';
    res.writeHead(200, { 'content-type': type });
    res.end(data);
  } catch {
    const index = await fs.readFile(path.join(distDir, 'index.html'));
    res.writeHead(200, { 'content-type': 'text/html' });
    res.end(index);
  }
}

function startServer() {
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://127.0.0.1');
    if (url.pathname === '/api/v1/topology') return sendJSON(res, topology);
    if (url.pathname === '/api/v1/topology/edge/latency') return sendJSON(res, latency);
    if (url.pathname === '/api/v1/namespaces') return sendJSON(res, { namespaces: ['nefi-demo'] });
    if (url.pathname === '/api/v1/agents') return sendJSON(res, { agents: [] });
    return sendFile(res, url.pathname);
  });
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, '127.0.0.1', () => resolve(server));
  });
}

function isMacSandboxLaunchFailure(err) {
  return /MachPortRendezvous|Permission denied|EPERM|SIGABRT/.test(String(err?.stack || err?.message || err));
}

function browserLaunchOptions(overrides = {}) {
  const options = { headless: true };
  if (browserChannel) options.channel = browserChannel;
  if (browserExecutablePath) options.executablePath = browserExecutablePath;
  if (singleProcessLaunch || overrides.singleProcess) options.args = ['--single-process'];
  return options;
}

async function canvasStats(page) {
  return page.evaluate(() => {
    const canvases = Array.from(document.querySelectorAll('.cy canvas'));
    let coloredPixels = 0;
    for (const canvas of canvases) {
      const ctx = canvas.getContext('2d', { willReadFrequently: true });
      if (!ctx || canvas.width === 0 || canvas.height === 0) continue;
      const data = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
      for (let i = 0; i < data.length; i += 4) {
        if (data[i + 3] > 0 && (data[i] > 20 || data[i + 1] > 20 || data[i + 2] > 20)) coloredPixels += 1;
      }
    }
    return { canvases: canvases.length, coloredPixels };
  });
}

async function selectEdgePanelText(page, edgeID) {
  const selected = await page.evaluate(id => window.__nefiTopologyTest?.selectEdge(id) === true, edgeID);
  assert.equal(selected, true, `test hook should select edge ${edgeID}`);
  const panel = page.locator('[data-testid="topology-edge-panel"]');
  await panel.waitFor({ state: 'visible', timeout: 5000 });
  return panel.innerText();
}

async function main() {
  await fs.access(path.join(distDir, 'index.html'));

  const server = await startServer();
  const address = server.address();
  const baseURL = `http://127.0.0.1:${address.port}`;
  if (serveOnly) {
    console.log(`[ui-topology-screenshot] serving ${baseURL}/topology?__nefi_test=1`);
    console.log('[ui-topology-screenshot] open this URL in a browser to review semantic, TCP-only, and service-backend edge rendering');
    await new Promise(resolve => {
      const stop = () => resolve();
      process.once('SIGINT', stop);
      process.once('SIGTERM', stop);
    });
    await new Promise(resolve => server.close(resolve));
    return;
  }

  let browser;
  try {
    const { chromium } = requireFromUI('playwright');
    try {
      browser = await chromium.launch(browserLaunchOptions());
    } catch (err) {
      if (!singleProcessLaunch && isMacSandboxLaunchFailure(err)) {
        console.error('[ui-topology-screenshot] Chromium launch was blocked by this macOS sandbox; retrying with --single-process for screenshot verification.');
        browser = await chromium.launch(browserLaunchOptions({ singleProcess: true }));
      } else {
        throw err;
      }
    }
    const page = await browser.newPage({ viewport: { width: 1280, height: 800 }, deviceScaleFactor: 1 });
    await page.goto(`${baseURL}/topology?__nefi_test=1`, { waitUntil: 'networkidle' });
    await page.waitForTimeout(1500);
    await page.waitForFunction(() => window.__nefiTopologyTest?.summary?.().edges === 3, null, { timeout: 5000 });

    const bodyText = await page.locator('body').innerText();
    assert.match(bodyText, /1\s+metrics/);
    assert.match(bodyText, /1\s+TCP-only/);
    assert.match(bodyText, /1\s+service backend/);
    assert.match(bodyText, /service backend/);

    const stats = await canvasStats(page);
    assert.ok(stats.canvases > 0, 'cytoscape canvas should be present');
    assert.ok(stats.coloredPixels > 500, `cytoscape canvas should be nonblank, got ${stats.coloredPixels} colored pixels`);

    const semanticText = await selectEdgePanelText(page, 'nefi-demo/client->nefi-demo/server');
    assert.match(semanticText, /metrics/);
    assert.match(semanticText, /Total/);
    assert.match(semanticText, /Success rate/);
    assert.match(semanticText, /Methods/);
    assert.match(semanticText, /TCP hints/);
    await page.waitForFunction(() => document.querySelector('[data-testid="topology-edge-panel"]')?.innerText.includes('P95'), null, { timeout: 5000 });

    const tcpOnlyText = await selectEdgePanelText(page, 'nefi-demo/client->10.0.0.15');
    assert.match(tcpOnlyText, /TCP only/);
    assert.match(tcpOnlyText, /TCP connection only/);
    assert.match(tcpOnlyText, /TCP hints/);
    assert.doesNotMatch(tcpOnlyText, /Total/);
    assert.doesNotMatch(tcpOnlyText, /Success rate/);
    assert.doesNotMatch(tcpOnlyText, /Methods/);

    const backendText = await selectEdgePanelText(page, 'service/nefi-demo/server->nefi-demo/server');
    assert.match(backendText, /metadata only/);
    assert.match(backendText, /selector backend/);
    assert.match(backendText, /Service backend metadata/);
    assert.doesNotMatch(backendText, /Protocol/);
    assert.doesNotMatch(backendText, /Total/);
    assert.doesNotMatch(backendText, /Success rate/);
    assert.doesNotMatch(backendText, /Methods/);
    assert.doesNotMatch(backendText, /TCP hints/);

    await page.screenshot({ path: outputPath, fullPage: false });
    console.log(`[ui-topology-screenshot] PASS ${outputPath} canvases=${stats.canvases} colored_pixels=${stats.coloredPixels}`);
  } finally {
    if (browser) await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
}

main().catch(err => {
  console.error(`[ui-topology-screenshot] FAIL: ${err.message}`);
  const launchFailure = String(err.stack || err.message);
  if (isMacSandboxLaunchFailure(err)) {
    console.error('[ui-topology-screenshot] Chromium is present, but this macOS execution sandbox blocked browser launch.');
    console.error('[ui-topology-screenshot] Rerun from a normal local terminal or an enabled browser automation session:');
    console.error('  make ui-topology-screenshot');
    console.error('[ui-topology-screenshot] Or force the local sandbox fallback:');
    console.error('  NEFI_TOPOLOGY_SCREENSHOT_SINGLE_PROCESS=1 make ui-topology-screenshot');
    console.error('[ui-topology-screenshot] Or use an existing browser executable from a normal local terminal:');
    console.error('  NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" make ui-topology-screenshot-existing-browser');
  } else if (/Executable doesn't exist|browserType\.launch/.test(launchFailure)) {
    console.error('[ui-topology-screenshot] Install a local Chromium runtime, then rerun:');
    console.error('  make ui-topology-screenshot');
    console.error('[ui-topology-screenshot] Or point to an existing Chromium-based browser executable:');
    console.error('  NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH=/path/to/chrome make ui-topology-screenshot-existing-browser');
  }
  process.exit(1);
});
