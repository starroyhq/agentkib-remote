// Interactive isolated services for development builds. Never loads production
// environment files, a real workspace, or a model runtime.
import { spawn, execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { cp, mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:https';
import { isIP } from 'node:net';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath, pathToFileURL } from 'node:url';

const app = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const args = process.argv.slice(2);
const options = {};
for (let i = 0; i < args.length; i += 2) {
  if (!['--backend', '--agentkib', '--bind', '--host', '--account-port', '--api-port', '--host-port'].includes(args[i]) || !args[i + 1]) {
    throw new Error('Usage: node tool/beta/start.mjs --backend PATH --agentkib PATH [--bind IP --host HOST --account-port PORT --api-port PORT --host-port PORT]');
  }
  options[args[i].slice(2)] = args[i + 1];
}
const bind = options.bind ?? '127.0.0.1';
const hostname = options.host ?? '127.0.0.1';
// Keep OpenSSL configuration and URLs unambiguous. IPv6 is intentionally not
// part of this small harness; a LAN IPv4 or resolvable DNS name is sufficient.
if (!isIP(bind) || isIP(bind) === 6 ||
    !/^(?:[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?)$/.test(hostname) ||
    hostname.includes('..') || hostname.length > 253 ||
    (bind !== '127.0.0.1' && !options.host)) {
  throw new Error('Use an explicit IPv4 bind address and a valid advertised IPv4 or DNS host.');
}
const port = (name, fallback) => {
  const value = options[name] ?? String(fallback);
  if (!/^\d+$/.test(value) || Number(value) > 65535) throw new Error('Invalid listen port');
  return Number(value);
};
const backend = resolve(options.backend ?? join(app, '../agentkib-backend'));
const agentkib = resolve(options.agentkib ?? join(app, '../agentkib'));
await mkdir(join(app, '.dart_tool/beta'), { recursive: true });
const directory = await mkdtemp(join(app, '.dart_tool/beta/run-'));
const privateFile = (name, value) => writeFile(join(directory, name), value, { mode: 0o600 });
const replacePrivateFile = async (name, value) => {
  const temporary = join(directory, `.${name}-${randomBytes(12).toString('hex')}.tmp`);
  try {
    await writeFile(temporary, value, { mode: 0o600, flag: 'wx' });
    await rename(temporary, join(directory, name));
  } finally { await rm(temporary, { force: true }); }
};
const servers = [];
let hostProcess, stopping = false, shutdownPromise;
let hostClosed = Promise.resolve();
let requestedExitCode = 0;
function shutdown() {
  if (shutdownPromise) return shutdownPromise;
  stopping = true;
  shutdownPromise = (async () => {
    let timer;
    // A child killed by a signal has exitCode == null but is already dead.
    // The close promise is registered at spawn, so an earlier exit cannot make
    // shutdown wait for an event that will never occur again.
    if (hostProcess?.exitCode === null && hostProcess.signalCode === null) {
      hostProcess.stdin.end();
      timer = setTimeout(() => hostProcess.kill('SIGKILL'), 5000);
    }
    try { await hostClosed; }
    finally { clearTimeout(timer); }
    for (const server of servers) {
      server.closeAllConnections();
      await new Promise(resolve => server.close(resolve));
    }
    await rm(directory, { recursive: true, force: true });
  })();
  return shutdownPromise;
}
function stop(exitCode) {
  requestedExitCode = Math.max(requestedExitCode, exitCode);
  void shutdown().then(() => process.exit(requestedExitCode), () => process.exit(1));
}
for (const signal of ['SIGTERM', 'SIGINT']) {
  // Keep handlers installed: a repeated identical signal must await cleanup,
  // rather than reverting to Node's immediate default termination.
  process.on(signal, () => stop(0));
}

try {
  const ca = join(directory, 'test-ca.pem');
  const certificate = join(directory, 'server.pem');
  const key = join(directory, 'server-key.pem');
  const caKey = join(directory, 'test-ca-key.pem');
  await privateFile('ca.cnf', '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=AgentKib temporary beta CA\n[ext]\nbasicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n');
  const san = `${isIP(hostname) ? 'IP' : 'DNS'}:${hostname}`;
  await privateFile('server.cnf', `[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=${hostname}\n[ext]\nsubjectAltName=${san}\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n`);
  const openssl = args => execFileSync('openssl', args, { stdio: 'ignore', cwd: directory });
  openssl(['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-keyout', caKey, '-out', ca, '-config', join(directory, 'ca.cnf')]);
  openssl(['req', '-new', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', join(directory, 'server.csr'), '-config', join(directory, 'server.cnf')]);
  openssl(['x509', '-req', '-in', join(directory, 'server.csr'), '-CA', ca, '-CAkey', caKey, '-CAcreateserial', '-days', '2', '-out', certificate, '-extfile', join(directory, 'server.cnf'), '-extensions', 'ext']);
  const tls = { key: await readFile(key), cert: await readFile(certificate) };
  const listen = async (server, listenPort) => {
    servers.push(server);
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(listenPort, bind, resolve);
    });
    return `https://${hostname}:${server.address().port}`;
  };
  // Separate ports intentionally keep web -> API cross-origin, matching the
  // real account site's Origin-required cookie authentication and CORS flow.
  const web = createServer(tls);
  const api = createServer(tls);
  const accountOrigin = await listen(web, port('account-port', 8443));
  const apiOrigin = await listen(api, port('api-port', 8444));
  const load = path => import(pathToFileURL(resolve(backend, path)).href);
  const [{ RelayBroker }, { Accounts }, { createHandlers }, { memoryStore }] = await Promise.all([
    load('services/relay/src/broker.mjs'), load('services/relay/src/accounts.mjs'),
    load('services/relay/src/server.mjs'), load('services/relay/test/helpers.mjs'),
  ]);
  const config = {
    controlDomain: 'control.example.test', previewDomain: 'preview.example.test',
    tunnelHost: 'tunnel.example.test', accountEnabled: true,
    accountOrigin, accountMobileDevelopment: true,
    dataKey: randomBytes(32).toString('hex'), adminToken: randomBytes(32).toString('base64url'),
  };
  const broker = await RelayBroker.open(config, {
    store: memoryStore(), issueCertificate: async () => { throw new Error('No certificate broker in isolated beta'); },
  });
  const accounts = new Accounts(broker, config);
  broker.accountsService = accounts;
  const username = 'synthetic_mobile';
  const password = `Beta-${randomBytes(24).toString('base64url')}!`;
  const { signupCode } = await accounts.signupCode();
  await accounts.signup({ username, password, signupCode }, '192.0.2.1');
  api.on('request', createHandlers(broker, config, new Map(), { trustProxyHeader: false }).api);

  // Build the unchanged real four-language site inside this disposable run,
  // because its build script writes relative to itself.
  const site = join(directory, 'account-web');
  await mkdir(site);
  await cp(join(backend, 'services/account-web/src'), join(site, 'src'), { recursive: true });
  await cp(join(backend, 'services/account-web/build.mjs'), join(site, 'build.mjs'));
  execFileSync(process.execPath, [join(site, 'build.mjs')], { stdio: 'ignore', env: {
    ...process.env, AGENTKIB_ACCOUNT_API_ORIGIN: apiOrigin,
    AGENTKIB_CONTROL_SUFFIX: 'control.example.test', AGENTKIB_ACCOUNT_MOBILE_DEVELOPMENT: '1',
  } });
  const securityHeaders = Object.fromEntries((await readFile(join(site, 'dist/_headers'), 'utf8'))
    .split('\n').filter(line => line.startsWith('  ')).map(line => {
      const index = line.indexOf(':'); return [line.slice(2, index), line.slice(index + 1).trim()];
    }));
  web.on('request', async (request, response) => {
    for (const [name, value] of Object.entries(securityHeaders)) response.setHeader(name, value);
    let pathname;
    try { pathname = new URL(request.url, accountOrigin).pathname; }
    catch { response.writeHead(400); response.end(); return; }
    const filename = pathname === '/' ? 'index.html' : pathname.slice(1);
    if (!['GET', 'HEAD'].includes(request.method) || !/^[a-zA-Z0-9_-]+\.(html|mjs|css)$/.test(filename)) {
      response.writeHead(404); response.end(); return;
    }
    try {
      const content = await readFile(join(site, 'dist', filename));
      response.setHeader('content-type', filename.endsWith('.mjs') ? 'text/javascript; charset=utf-8' : filename.endsWith('.css') ? 'text/css; charset=utf-8' : 'text/html; charset=utf-8');
      response.writeHead(200); response.end(request.method === 'HEAD' ? undefined : content);
    } catch { response.writeHead(404); response.end(); }
  });
  await privateFile('host-config.json', JSON.stringify({ tlsKey: key, tlsCertificate: certificate,
    tlsCaCertificate: ca, bindHost: bind, publicHost: hostname, port: port('host-port', 8445) }));
  if (stopping) throw new Error('Shutdown already started');
  hostProcess = spawn(process.execPath, [join(app, 'tool/integration_host/start.mjs'), agentkib, join(directory, 'host-config.json')], {
    stdio: ['pipe', 'pipe', 'pipe'],
    // Keep the fixture's own mkdtemp state under the parent's cleanup boundary,
    // including when SIGKILL prevents the child's cleanup hooks from running.
    env: { ...process.env, TMPDIR: directory, TMP: directory, TEMP: directory },
  });
  hostClosed = new Promise(resolve => hostProcess.once('close', resolve));
  hostProcess.stdin.on('error', () => { /* Child exit races with shutdown's EOF. */ });
  // Never forward this pipe: it contains a temporary pairing secret.
  hostProcess.stderr.resume();
  const hostLines = createInterface({ input: hostProcess.stdout });
  const host = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('Synthetic host startup timed out')), 30000);
    const failed = () => { clearTimeout(timer); reject(new Error('Synthetic host failed to start')); };
    hostProcess.once('error', failed); hostProcess.once('exit', failed);
    hostLines.once('line', line => {
      clearTimeout(timer); hostProcess.removeListener('exit', failed);
      try { const ready = JSON.parse(line); if (ready.event !== 'ready') throw new Error(); resolve(ready); }
      catch { reject(new Error('Invalid synthetic host readiness')); }
    });
  });
  hostProcess.once('exit', () => { if (!stopping) stop(1); });
  const credentials = { username, password, hostOrigin: host.origin, pairingCode: host.code };
  await privateFile('credentials.json', JSON.stringify(credentials, null, 2));
  await privateFile('build-defines.json', JSON.stringify({ AGENTKIB_DEV: true,
    AGENTKIB_API_ORIGIN: apiOrigin, AGENTKIB_ACCOUNT_ORIGIN: accountOrigin,
    AGENTKIB_TEST_CA_PEM_BASE64: (await readFile(ca)).toString('base64'),
  }, null, 2));
  await privateFile('environment.json', JSON.stringify({ accountOrigin, apiOrigin, hostOrigin: host.origin, hostPid: hostProcess.pid,
    ca, credentials: join(directory, 'credentials.json'), defines: join(directory, 'build-defines.json'),
  }, null, 2));
  const refreshPairing = () => new Promise((resolve, reject) => {
    const requestId = randomBytes(12).toString('hex');
    const cleanup = () => {
      clearTimeout(timer);
      hostLines.removeListener('line', received);
      hostProcess.removeListener('close', failed);
    };
    const failed = () => { cleanup(); reject(new Error('Pairing refresh failed')); };
    const received = line => {
      let response;
      try { response = JSON.parse(line); } catch { failed(); return; }
      // A late response from a timed-out request cannot satisfy another one.
      if (response.event !== 'pair' || response.requestId !== requestId) return;
      if (typeof response.code !== 'string' || !/^\d{8}$/.test(response.code)) { failed(); return; }
      cleanup();
      resolve(response.code);
    };
    const timer = setTimeout(failed, 10000);
    hostLines.on('line', received);
    hostProcess.once('close', failed);
    hostProcess.stdin.write(`${JSON.stringify({ operation: 'pair', requestId })}\n`, error => {
      if (error) failed();
    });
  });
  let refreshingPair = false;
  const commands = createInterface({ input: process.stdin });
  commands.on('line', async line => {
    if (stopping || !line.trim()) return;
    if (line.trim() !== 'pair') {
      process.stderr.write('Unknown command. Use pair to refresh the test pairing code.\n');
      return;
    }
    if (refreshingPair) {
      process.stderr.write('Pairing refresh is already in progress.\n');
      return;
    }
    refreshingPair = true;
    try {
      const pairingCode = await refreshPairing();
      if (stopping) return;
      await replacePrivateFile('credentials.json', JSON.stringify({ ...credentials, pairingCode }, null, 2));
      credentials.pairingCode = pairingCode;
      if (!stopping) process.stdout.write(`${JSON.stringify({ event: 'pair-refreshed' })}\n`);
    } catch {
      if (!stopping) process.stderr.write('Pairing refresh failed. The service remains running; retry pair.\n');
    } finally { refreshingPair = false; }
  });
  commands.on('close', () => stop(0));
  process.stdout.write(`${JSON.stringify({ event: 'ready', directory, accountOrigin, apiOrigin, hostOrigin: host.origin })}\n`);
} catch {
  // Errors from HTTP/password/runtime dependencies may contain request data.
  process.stderr.write('Isolated beta startup failed. Check source dependencies, OpenSSL and requested ports.\n');
  await shutdown();
  process.exitCode = 1;
}
