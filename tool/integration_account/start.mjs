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
const load = path => import(pathToFileURL(resolve(source, path)).href);
const [{ RelayBroker }, { Accounts }, { createHandlers }, { memoryStore }] = await Promise.all([
  load('services/relay/src/broker.mjs'),
  load('services/relay/src/accounts.mjs'),
  load('services/relay/src/server.mjs'),
  load('services/relay/test/helpers.mjs'),
]);
const config = {
  controlDomain: 'control.example.test', previewDomain: 'preview.example.test',
  tunnelHost: 'tunnel.example.test', accountEnabled: true,
  accountOrigin: 'https://account.example.test', accountMobileDevelopment: true,
  dataKey: randomBytes(32).toString('hex'), adminToken: randomBytes(32).toString('base64url'),
};
const broker = await RelayBroker.open(config, {
  store: memoryStore(), issueCertificate: async () => { throw new Error('Certificate issuance is outside this fixture'); },
});
const accounts = new Accounts(broker, config);
broker.accountsService = accounts;
const { signupCode } = await accounts.signupCode();
const directory = await mkdtemp(join(tmpdir(), 'agentkib-native-account-'));
const credentials = join(directory, 'credentials.json');
await writeFile(credentials, JSON.stringify({ signupCode }), { mode: 0o600 });
const handlers = createHandlers(broker, config, new Map(), { trustProxyHeader: false });
const server = createServer(handlers.api);
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
// Only a loopback endpoint is emitted, never a cookie, token or key.
process.stdout.write(JSON.stringify({ event: 'ready', origin: `http://127.0.0.1:${server.address().port}`, credentials }) + '\n');
let closing = false;
const close = () => {
  if (closing) return;
  closing = true;
  server.closeAllConnections();
  server.close(() => { void rm(directory, { recursive: true, force: true }).then(() => process.exit(0)); });
};
process.stdin.resume();
process.stdin.on('end', close);
process.on('SIGTERM', close);
process.on('SIGINT', close);
