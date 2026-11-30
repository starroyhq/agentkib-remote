// Test-only harness: actual WebAccessService + ConversationHub, isolated state,
// ephemeral loopback TLS. Native receipt mode uses a real isolated runtime
// and native Codex against an offline Responses fixture, never user sessions.
import { createRequire } from 'node:module';
import { mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { rmSync } from 'node:fs';
import { delimiter, join, resolve } from 'node:path';
import { networkInterfaces, tmpdir } from 'node:os';
import { createServer as httpServer, request as httpRequest } from 'node:http';
import { createServer as httpsServer } from 'node:https';
import { execFileSync, spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';

const source = resolve(process.argv[2] ?? '');
// Optional private configuration is only used by the interactive beta harness.
// The existing integration test remains loopback-only with its own certificate.
const fixtureConfig = process.argv[3]
  ? JSON.parse(await readFile(resolve(process.argv[3]), 'utf8')) : {};
const directTest = process.env.AGENTKIB_TEST_DIRECT === '1';
const readStateTest = process.env.AGENTKIB_TEST_READ_STATE === '1';
const longMessageTest = process.env.AGENTKIB_TEST_LONG_MESSAGE === '1';
let realBackend, nativeFixture;
const dir = await mkdtemp(join(tmpdir(), 'agentkib-flutter-integration-'));
// Also clean up if source loading, certificate or listener setup fails.
process.once('exit', () => {
  rmSync(dir, { recursive: true, force: true });
  if (nativeFixture?.directory) rmSync(nativeFixture.directory, { recursive: true, force: true });
});
const desktop = join(source, 'apps/desktop');
const require = createRequire(join(desktop, 'package.json'));
// Compile the host's TypeScript using its own toolchain. Jiti's parser can
// reject valid exports of imported bindings when the export precedes the import.
const { createServer: createViteServer } = await import(pathToFileURL(require.resolve('vite')).href);
const vite = await createViteServer({
  root: desktop,
  configFile: false,
  envFile: false,
  appType: 'custom',
  cacheDir: join(dir, 'vite-cache'),
  logLevel: 'silent',
  optimizeDeps: { noDiscovery: true, include: [] },
  ssr: { noExternal: [/^@agentkib\//] },
  server: { middlewareMode: true, watch: null, ws: false },
});
const loadHostModule = (file) => vite.ssrLoadModule(join(source, file));
const { WebAccessService, createWebControlState } = await loadHostModule('apps/desktop/electron/main/web/service.ts');
const { RuntimeRequestError } = await loadHostModule('apps/desktop/electron/main/runtime-host.ts');
const { ConversationHub } = await loadHostModule('apps/desktop/electron/main/conversation-hub.ts');
let workspace = join(dir, 'workspace');
await mkdir(workspace);
await writeFile(join(workspace, 'preview.html'), '<!doctype html><link rel="stylesheet" href="style.css"><p>LAN fixture</p><script src="app.js"></script>');
await writeFile(join(workspace, 'style.css'), 'p { color: rgb(0, 128, 0) }');
await writeFile(join(workspace, 'app.js'), 'document.body.dataset.ready = "yes";');
const key = fixtureConfig.tlsKey ?? join(dir, 'tls-key.pem');
const certificate = fixtureConfig.tlsCertificate ?? join(dir, 'tls-cert.pem');
if (!fixtureConfig.tlsKey || !fixtureConfig.tlsCertificate) {
await writeFile(join(dir, 'openssl.cnf'), '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,digitalSignature,keyEncipherment,keyCertSign\nextendedKeyUsage=serverAuth\n');
execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
  '-keyout', key, '-out', certificate, '-config', join(dir, 'openssl.cnf')], { stdio: 'ignore' });
}
const reservation = httpServer();
await new Promise((ok) => reservation.listen(0, '127.0.0.1', ok));
const backendPort = reservation.address().port;
await new Promise((ok) => reservation.close(ok));
const tlsOptions = { key: await readFile(key), cert: await readFile(certificate) };
const routeRequests = { public: 0, direct: 0, previewPublic: 0, previewDirect: 0 };
let publicEnabled = true, directEnabled = false, dropNextSendResponse = false;
const routeServers = new Set(), routeSockets = new Map();
function proxy(port, route) {
  const server = httpsServer(tlsOptions, (req, res) => {
  routeRequests[route]++;
  if (route === 'public' && !publicEnabled || (route === 'direct' || route === 'previewDirect') && !directEnabled) {
    req.socket.destroy(); return;
  }
  const drop = req.method === 'POST' && req.url?.endsWith('/send') && dropNextSendResponse;
  if (drop) dropNextSendResponse = false;
  const upstream = httpRequest({ hostname: '127.0.0.1', port,
    path: req.url, method: req.method, headers: req.headers }, (response) => {
    if (drop) { response.resume(); response.once('end', () => res.destroy()); return; }
    res.writeHead(response.statusCode ?? 502, response.headers);
    response.pipe(res);
  });
  upstream.on('error', () => { if (!res.headersSent) res.writeHead(502); res.end(); });
  req.on('aborted', () => upstream.destroy());
  res.on('close', () => upstream.destroy());
  req.pipe(upstream);
  });
  const sockets = new Set(); routeServers.add(server); routeSockets.set(server, sockets);
  server.on('connection', socket => { sockets.add(socket); socket.once('close', () => sockets.delete(socket)); });
  return server;
}
const tls = proxy(backendPort, 'public');
await new Promise((ok, reject) => {
  tls.once('error', reject);
  tls.listen(fixtureConfig.port ?? 0, fixtureConfig.bindHost ?? '127.0.0.1', ok);
});
const origin = `https://${fixtureConfig.publicHost ?? (directTest ? 'localhost' : '127.0.0.1')}:${tls.address().port}`;
let sessionId = 'integration-session';
const workspaceId = 'integration-workspace';
let runtimeSerial = 0;
async function backendRequest(method, params) {
  const response = await realBackend.handleAsync({ jsonrpc: '2.0', id: ++runtimeSerial, method, params });
  if (response.error) throw new RuntimeRequestError(response.error);
  return response.result;
}
if (readStateTest) {
  // Actual Codex app-server writes only to a new synthetic home and talks to
  // the local offline Responses fixture. No real conversation or account data.
  const { verifyReadState } = await import(pathToFileURL(join(source, 'apps/desktop/scripts/verify-codex-read-state.mjs')));
  nativeFixture = await verifyReadState(process.env.AGENTKIB_TEST_CODEX ?? 'codex', { keep: true });
  workspace = join(nativeFixture.directory, 'workspace');
  const { BackendStore } = await loadHostModule('packages/backend/src/store.ts');
  const { TypeScriptBackend } = await loadHostModule('packages/backend/src/index.ts');
  const { createIsolatedWorkerEnvironment } = require(join(source, 'apps/desktop/scripts/backend-worker-smoke-environment.cjs'));
  const dataDir = join(dir, 'runtime');
  const store = new BackendStore(join(dataDir, 'agentkib.db'));
  store.sql.run('INSERT INTO workspaces(id,canonical_path,name,status,last_discovered_at) VALUES(?,?,?,?,?)', workspaceId, workspace, 'Synthetic native receipt workspace', 'healthy', new Date().toISOString());
  store.sessions.sync(workspaceId, 'codex', [{ native_ref: nativeFixture.threadId, agent: 'codex', title: 'Synthetic native result', created_at: new Date().toISOString(), updated_at: new Date().toISOString(), message_count: 2, archived: false, sidechain: false, availability: 'readable', origin: 'interactive' }]);
  sessionId = store.sessions.id('codex', nativeFixture.threadId);
  store.close();
  // The runtime's CLI resolver must observe the same binary as the native
  // acceptance, including an explicitly selected side-by-side test version.
  const nativeBin = join(dir, 'native-bin');
  await mkdir(nativeBin);
  const nativeCommand = process.env.AGENTKIB_TEST_CODEX ?? 'codex';
  const nativeExecutable = nativeCommand.startsWith('/') ? nativeCommand
    : execFileSync('which', [nativeCommand], { encoding: 'utf8' }).trim().split(/\r?\n/)[0];
  await symlink(nativeExecutable, join(nativeBin, 'codex'));
  const environment = { ...createIsolatedWorkerEnvironment(join(dir, 'isolation'), {
    PATH: `${nativeBin}${delimiter}${process.env.PATH ?? ''}`,
  }), CODEX_HOME: join(nativeFixture.directory, 'codex'), AGENTKIB_SYNTHETIC_KEY: 'offline-fixture-not-a-credential' };
  const mcpReservation = httpServer();
  await new Promise(ok => mcpReservation.listen(0, '127.0.0.1', ok));
  const mcpPort = mcpReservation.address().port;
  await new Promise(ok => mcpReservation.close(ok));
  await writeFile(join(dataDir, 'preferences.json'), JSON.stringify({
    session_index_enabled: true,
    mcp_network: { port: mcpPort, lan_enabled: false, lan_risk_accepted: false },
  }));
  realBackend = new TypeScriptBackend(environment);
  await backendRequest('backend.initialize', { dataDir });
}
async function nativeReadOperation(type) {
  const { SharedRpcClient } = await import(pathToFileURL(join(source, 'apps/desktop/scripts/verify-codex-shared-server.mjs')));
  const child = spawn(process.env.AGENTKIB_TEST_CODEX ?? 'codex', ['app-server', '--stdio'], {
    cwd: workspace,
    env: { PATH: process.env.PATH, HOME: nativeFixture.directory,
      CODEX_HOME: join(nativeFixture.directory, 'codex'),
      AGENTKIB_SYNTHETIC_KEY: 'offline-fixture-not-a-credential' },
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  const peer = new SharedRpcClient(frame => child.stdin.write(frame + '\n'), () => child.kill('SIGTERM'));
  child.stderr.resume();
  let pending = '';
  child.stdout.on('data', chunk => {
    pending += chunk;
    let end;
    while ((end = pending.indexOf('\n')) >= 0) {
      const line = pending.slice(0, end); pending = pending.slice(end + 1);
      if (line) peer.receive(Buffer.from(line));
    }
  });
  child.on('error', error => peer.fail(error));
  try {
    await peer.initialize('agentkib_flutter_native_reader');
    const state = (await peer.request('thread/read', { threadId: nativeFixture.threadId, includeTurns: false })).readState;
    await peer.request('thread/readState/update', { threadId: nativeFixture.threadId,
      expectedRevision: state.revision, operation: { type } });
  } finally {
    peer.close();
    if (child.exitCode === null) await new Promise(ok => {
      const timer = setTimeout(() => { child.kill('SIGKILL'); ok(); }, 2000);
      child.once('close', () => { clearTimeout(timer); ok(); });
    });
  }
}
let revision = 4, seq = 0, subscriptions = 0, sendCount = 0, longMessageMatched = false;
const active = new Set(), receipts = new Map();
const history = [{ id: 'integration-history', kind: 'user-message', turn_id: 'integration-turn',
  content: 'Synthetic integration history', attachment_count: 0, truncated: false }];
const live = () => ({ sessionId, workspaceId, runtimeBootId: 'integration-runtime',
  status: 'idle', revision, turnId: 'integration-turn', sendEnabled: true, stopEnabled: false,
  executionMode: 'codex-managed', approvals: [], questions: [], streamText: '' });
const event = (subscriptionId, type, payload) => ({ protocolVersion: 2,
  subscriptionId, sessionId, runtimeBootId: 'integration-runtime', epoch: 'integration-epoch',
  seq, cursor: `integration:${seq}`, type, payload });
let hub;
const runtimeRequest = async (params) => {
  if (readStateTest) return backendRequest('web.request', params);
  switch (params.operation) {
    case 'catalog': return { sessions: [{ id: sessionId, workspace_id: workspaceId, agent: 'codex',
      title: 'Synthetic integration session', availability: 'readable', archived: false,
      message_count: history.length }], indexEnabled: true };
    case 'events': return { events: [...history], warnings: [] };
    case 'live': return live();
    case 'capabilities': return { sessionId, executionMode: 'codex-managed', status: 'idle',
      features: { send: { available: true }, inspect: { available: true } } };
    case 'send': {
      sendCount++;
      if (longMessageTest) longMessageMatched = params.text === '简体中文'.repeat(50000);
      const ack = { accepted: true, requestId: params.requestId, sessionId, turnId: 'integration-turn' };
      receipts.set(params.requestId, { found: true, requestId: params.requestId, sessionId,
        deviceId: params.deviceId, operation: 'send', runtimeBootId: 'integration-runtime',
        expectedRevision: params.expectedRevision, status: 'accepted', completionObserved: false, ack });
      revision++;
      setTimeout(() => {
        seq++;
        for (const id of active) hub.notification('sessions.event', event(id, 'text-delta',
          { text: 'Synthetic 😀 reply', offset: 0, itemId: 'integration-reply', turnId: 'integration-turn' }));
        seq++;
        for (const id of active) hub.notification('sessions.event', event(id, 'state', live()));
      }, 20);
      return ack;
    }
    default: throw new Error(`Unsupported synthetic operation: ${params.operation}`);
  }
};
hub = new ConversationHub(async (method, params) => {
  if (method === 'sessions.unsubscribe') { active.delete(params.subscriptionId); return { ok: true }; }
  if (method !== 'sessions.subscribe') throw new Error(`Unsupported synthetic method: ${method}`);
  const subscriptionId = `integration-subscription-${++subscriptions}`; active.add(subscriptionId);
  return { subscriptionId, cursor: `integration:${seq}`, events: [event(subscriptionId, 'snapshot',
    { live: live(), items: [...history] })] };
});
const service = new WebAccessService({ dataDir: dir, staticDir: dir, runtimeRequest,
  conversationHub: hub, sharedControl: createWebControlState(), verifiedCodex: true,
  workspaceRequest: async () => [{ id: workspaceId, name: 'Synthetic workspace', path: workspace }],
  receiptRequest: async ({ requestId, deviceId }) => {
    const receipt = receipts.get(requestId);
    return receipt?.deviceId === deviceId ? receipt : { found: false, requestId };
  },
});
let stopping = false;
async function shutdown() {
  if (stopping) return; stopping = true;
  await service.shutdown();
  await realBackend?.close();
  for (const server of routeServers) {
    for (const socket of routeSockets.get(server)) socket.destroy();
    server.closeAllConnections();
  }
  await Promise.all([...routeServers].map(server => new Promise(ok => server.close(ok))));
  await vite.close();
  await rm(dir, { recursive: true, force: true });
  if (nativeFixture?.directory) await rm(nativeFixture.directory, { recursive: true, force: true });
}
process.once('SIGTERM', () => void shutdown().finally(() => process.exit(0)));
process.once('SIGINT', () => void shutdown().finally(() => process.exit(0)));
await service.initialize();
await service.request({ operation: 'configure', enabled: true, port: backendPort,
  externalOrigin: origin, experimentalEnabled: true, allowedWorkspaceIds: [workspaceId] });
let directServers = [], directConnection;
if (directTest) {
  const address = Object.values(networkInterfaces()).flat().find(item => item &&
    item.family === 'IPv4' && !item.internal &&
    /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(item.address))?.address;
  if (!address) throw new Error('Direct fixture requires an assigned private IPv4 interface');
  const targets = service.relayTargets();
  const previewPublic = proxy(targets.preview.port, 'previewPublic');
  await new Promise((ok, reject) => { previewPublic.once('error', reject); previewPublic.listen(0, '127.0.0.1', ok); });
  const previewOrigin = `https://localhost:${previewPublic.address().port}`;
  await service.setRelayOrigins(origin, previewOrigin);
  for (const [name, target] of [['direct', targets.control], ['previewDirect', targets.preview]]) {
    const server = proxy(target.port, name);
    await new Promise((ok, reject) => { server.once('error', reject); server.listen(0, address, ok); });
    directServers.push(server);
  }
  directConnection = { version: 1, controlOrigin: origin, previewOrigin,
    candidates: [{ address, controlPort: directServers[0].address().port, previewPort: directServers[1].address().port }] };
  // The production RelayManager has separate real-TLS tests. This isolated
  // fixture supplies only discovery metadata, never contacts a cloud broker.
  const { RelayManager } = await loadHostModule('apps/desktop/electron/main/web/relay/manager.ts');
  const relay = new RelayManager({ stateDirectory: dir, frpcPath: '/unused', target: targets.control, preview: targets.preview });
  Object.defineProperty(relay, 'directConnection', { get: () => directConnection });
  service.relay = relay;
}
const status = await service.request({ operation: 'generate-code', access: readStateTest ? 'read' : 'full' });
// This stdout pipe is consumed in memory by the Dart test; never print it to a log.
process.stdout.write(`${JSON.stringify({ event: 'ready', origin,
  certificate: fixtureConfig.tlsCaCertificate ?? certificate, code: status.code.value,
  ...(readStateTest ? { sessionId } : {}) })}\n`);
const lines = createInterface({ input: process.stdin });
let commands = Promise.resolve();
lines.on('line', (line) => {
  commands = commands.then(async () => {
    if (stopping) return;
    let pairingRequest;
    try {
      const command = JSON.parse(line);
      if (readStateTest && ['native-read', 'native-unread'].includes(command.operation)) {
        await nativeReadOperation(command.operation === 'native-read' ? 'read' : 'unread');
        process.stdout.write(`${JSON.stringify({ event: command.operation })}\n`);
        return;
      }
      if (command.operation === 'pair') {
        if (typeof command.requestId !== 'string' || !/^[a-f0-9]{24}$/.test(command.requestId)) throw new Error('Invalid fixture request');
        pairingRequest = command.requestId;
        const next = await service.request({ operation: 'generate-code', access: readStateTest ? 'read' : 'full' });
        if (typeof next.code?.value !== 'string' || !/^\d{8}$/.test(next.code.value)) throw new Error('Invalid pairing code');
        // Consumed only by the beta parent's private pipe, never a terminal.
        process.stdout.write(`${JSON.stringify({ event: 'pair', requestId: pairingRequest, code: next.code.value })}\n`);
        return;
      }
      if (command.operation === 'route') {
        if (!directTest) throw new Error('Direct fixture is disabled');
        if (typeof command.direct === 'boolean') {
          directEnabled = command.direct;
          if (!directEnabled) for (const server of directServers) for (const socket of routeSockets.get(server)) socket.destroy();
        }
        if (typeof command.public === 'boolean') {
          publicEnabled = command.public;
          if (!publicEnabled) for (const socket of routeSockets.get(tls)) socket.destroy();
        }
        if (command.dropNextSendResponse === true) dropNextSendResponse = true;
      }
      else if (command.operation === 'revoke') await service.request({ operation: 'revoke', id: command.id });
      else if (command.operation !== 'stats') throw new Error('Unknown fixture command');
      // streams：宿主此刻登记的事件流条数（只读计数，不含任何内容）。
      process.stdout.write(`${JSON.stringify({ event: command.operation, sendCount, routeRequests,
        streams: service.streams?.size ?? null, ...(longMessageTest && { longMessageMatched }) })}\n`);
    } catch {
      if (pairingRequest) process.stdout.write(`${JSON.stringify({ event: 'pair', requestId: pairingRequest, failed: true })}\n`);
      process.stderr.write('Fixture admin command failed\n');
    }
  });
});
lines.on('close', () => void shutdown().finally(() => process.exit(0)));
