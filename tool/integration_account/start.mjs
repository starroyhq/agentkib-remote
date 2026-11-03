// Loads the existing backend without touching its files, databases or settings.
import { createServer } from 'node:http';
import { randomBytes } from 'node:crypto';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const source = process.argv[2];
if (!source) throw new Error('Pass the agentkib-backend source directory');
const withHost = process.argv[4] === 'host';
const desktopSource = process.env.AGENTKIB_DESKTOP_SOURCE;
if (withHost && !desktopSource) throw new Error('AGENTKIB_DESKTOP_SOURCE is required for the real desktop handshake');
const load = path => import(pathToFileURL(resolve(source, path)).href);
const [{ RelayBroker, digest }, { Accounts }, { createHandlers }, { memoryStore }] = await Promise.all([
  load('services/relay/src/broker.mjs'),
  load('services/relay/src/accounts.mjs'),
  load('services/relay/src/server.mjs'),
  load('services/relay/test/helpers.mjs'),
]);
const config = {
  controlDomain: 'control.remote.agentkib.com', previewDomain: 'preview.example.test',
  tunnelHost: 'tunnel.example.test', accountEnabled: true,
  accountOrigin: 'https://account.example.test', accountMobileDevelopment: true,
  dataKey: randomBytes(32).toString('hex'), adminToken: randomBytes(32).toString('base64url'),
  monthlyTrafficLimitBytes: Number(process.argv[3] ?? 100) * 1_000_000_000,
};
const broker = await RelayBroker.open(config, {
  store: memoryStore(), issueCertificate: async () => { throw new Error('Certificate issuance is outside this fixture'); },
});
const accounts = new Accounts(broker, config);
broker.accountsService = accounts;
// Seed a separate synthetic owner through the actual signup, desktop PKCE and
// registration services. No raw database records or production settings.
const owner = { username: 'synthetic_owner', password: 'Synthetic owner integration phrase 749!' };
const registered = await accounts.signup(owner, '192.0.2.1');
const verifier = randomBytes(32).toString('base64url');
const redirectUri = 'http://127.0.0.1:49151/callback';
const authorization = await accounts.authorize({ kind: 'web', tokenHash: digest(registered.cookie) }, {
  redirectUri, state: randomBytes(32).toString('base64url'),
  codeChallenge: Buffer.from(digest(verifier), 'hex').toString('base64url'),
});
const desktop = await accounts.exchange({ grantType: 'authorization_code',
  code: new URL(authorization.redirectUri).searchParams.get('code'), codeVerifier: verifier, redirectUri,
}, '192.0.2.1');
const desktopIdentity = { kind: 'desktop', tokenHash: digest(desktop.accessToken) };
const devices = [];
for (const name of ['Studio', 'Studio', undefined]) {
  const credential = randomBytes(32).toString('base64url');
  const device = await accounts.register(desktopIdentity, {
    registrationId: randomBytes(16).toString('hex'), credential,
    ...(name === undefined ? {} : { name }),
  }, '192.0.2.1');
  // Device credentials stay in this process's private temporary fixture file.
  devices.push({ ...device, credential });
}
const directory = await mkdtemp(join(tmpdir(), 'agentkib-native-account-'));
const credentials = join(directory, 'credentials.json');
const handlers = createHandlers(broker, config, new Map(), { trustProxyHeader: false });
const server = createServer(handlers.api);
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const apiOrigin = `http://127.0.0.1:${server.address().port}`;
let host;
if (withHost) {
  try {
    const { startAccountHostFixture } = await load('services/relay/test/account-host-fixture.mjs');
    host = await startAccountHostFixture({ desktopSource, apiOrigin, device: devices[0], credential: devices[0].credential });
  } catch {
    // Bounded startup failure only: do not echo framework errors that might
    // include request bodies or credentials from the synthetic service.
    process.stdout.write(JSON.stringify({ event: 'error', code: 'account_host_fixture_unavailable' }) + '\n');
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
    await rm(directory, { recursive: true, force: true });
    process.exit(1);
  }
}
await writeFile(credentials, JSON.stringify({ owner, devices,
  ...(host ? { host: { controlOrigin: host.controlOrigin, port: host.port, code: host.code } } : {}),
}), { mode: 0o600 });
// Only a loopback endpoint is emitted, never a cookie, token or key.
process.stdout.write(JSON.stringify({ event: 'ready', origin: apiOrigin, credentials }) + '\n');
let closing = false;
const close = () => {
  if (closing) return;
  closing = true;
  void (async () => {
    await host?.close();
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
    await rm(directory, { recursive: true, force: true });
    process.exit(0);
  })().catch(() => process.exit(1));
};
process.stdin.resume();
process.stdin.on('end', close);
process.on('SIGTERM', close);
process.on('SIGINT', close);
