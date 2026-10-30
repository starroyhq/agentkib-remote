// Test-only harness: actual WebAccessService + ConversationHub, isolated state,
// ephemeral loopback TLS, and a synthetic runtime that never launches a model.
import { createRequire } from 'node:module';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { networkInterfaces, tmpdir } from 'node:os';
import { createServer as httpServer, request as httpRequest } from 'node:http';
import { createServer as httpsServer } from 'node:https';
import { execFileSync } from 'node:child_process';
import { createInterface } from 'node:readline';

const source = resolve(process.argv[2] ?? '');
// Optional private configuration is only used by the interactive beta harness.
// The existing integration test remains loopback-only with its own certificate.
const fixtureConfig = process.argv[3]
  ? JSON.parse(await readFile(resolve(process.argv[3]), 'utf8')) : {};
const require = createRequire(join(source, 'apps/desktop/package.json'));
const { createJiti } = require(join(source, 'node_modules/.pnpm/node_modules/jiti'));
const jiti = createJiti(import.meta.url, { fsCache: false });
const { WebAccessService, createWebControlState } = await jiti.import(join(source, 'apps/desktop/electron/main/web/service.ts'));
const { ConversationHub } = await jiti.import(join(source, 'apps/desktop/electron/main/conversation-hub.ts'));
const directTest = process.env.AGENTKIB_TEST_DIRECT === '1';
const dir = await mkdtemp(join(tmpdir(), 'agentkib-flutter-integration-'));
const workspace = join(dir, 'workspace');
await mkdir(workspace);
await writeFile(join(workspace, 'preview.html'), '<!doctype html><link rel="stylesheet" href="style.css"><p>LAN fixture</p><script src="app.js"></script>');
await writeFile(join(workspace, 'style.css'), 'p { color: rgb(0, 128, 0) }');
await writeFile(join(workspace, 'app.js'), 'document.body.dataset.ready = "yes";');
// Also remove a fixture whose certificate/listener initialization fails before
// the normal async shutdown hooks have been installed.
process.once('exit', () => rmSync(dir, { recursive: true, force: true }));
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
const sessionId = 'integration-session', workspaceId = 'integration-workspace';
let revision = 4, seq = 0, subscriptions = 0, sendCount = 0;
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
  for (const server of routeServers) {
    for (const socket of routeSockets.get(server)) socket.destroy();
    server.closeAllConnections();
  }
  await Promise.all([...routeServers].map(server => new Promise(ok => server.close(ok))));
  await rm(dir, { recursive: true, force: true });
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
  const { RelayManager } = await jiti.import(join(source, 'apps/desktop/electron/main/web/relay/manager.ts'));
  const relay = new RelayManager({ stateDirectory: dir, frpcPath: '/unused', target: targets.control, preview: targets.preview });
  Object.defineProperty(relay, 'directConnection', { get: () => directConnection });
  service.relay = relay;
}
const status = await service.request({ operation: 'generate-code', access: 'full' });
// This stdout pipe is consumed in memory by the Dart test; never print it to a log.
process.stdout.write(`${JSON.stringify({ event: 'ready', origin,
  certificate: fixtureConfig.tlsCaCertificate ?? certificate, code: status.code.value })}\n`);
const lines = createInterface({ input: process.stdin });
let commands = Promise.resolve();
lines.on('line', (line) => {
  commands = commands.then(async () => {
    if (stopping) return;
    let pairingRequest;
    try {
      const command = JSON.parse(line);
      if (command.operation === 'pair') {
        if (typeof command.requestId !== 'string' || !/^[a-f0-9]{24}$/.test(command.requestId)) throw new Error('Invalid fixture request');
        pairingRequest = command.requestId;
        const next = await service.request({ operation: 'generate-code', access: 'full' });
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
        streams: service.streams?.size ?? null })}\n`);
    } catch {
      if (pairingRequest) process.stdout.write(`${JSON.stringify({ event: 'pair', requestId: pairingRequest, failed: true })}\n`);
      process.stderr.write('Fixture admin command failed\n');
    }
  });
});
lines.on('close', () => void shutdown().finally(() => process.exit(0)));
