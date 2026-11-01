import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { access, readFile, readdir, rm, stat } from 'node:fs/promises';
import { request as httpsRequest } from 'node:https';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const app = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const delay = milliseconds => new Promise(resolve => setTimeout(resolve, milliseconds));
async function within(promise, milliseconds) {
  let timer;
  try {
    return await Promise.race([promise, new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error('Harness process did not finish cleanup')), milliseconds);
    })]);
  } finally { clearTimeout(timer); }
}

async function launchForShutdown(t) {
  const child = spawn(process.execPath, [join(app, 'tool/beta/start.mjs'),
    '--backend', process.env.AGENTKIB_BACKEND_SOURCE ?? join(app, '../agentkib-backend'),
    '--agentkib', process.env.AGENTKIB_SOURCE ?? join(app, '../agentkib'),
    '--account-port', '0', '--api-port', '0', '--host-port', '0'], { stdio: ['pipe', 'pipe', 'pipe'] });
  child.stderr.resume();
  const lines = createInterface({ input: child.stdout });
  const closed = new Promise(resolve => child.once('close', (code, signal) => resolve({ code, signal })));
  let ready, environment;
  t.after(async () => {
    // If a regression leaves a stopped/orphan fixture, the test still owns it.
    if (environment?.hostPid && child.exitCode === null) {
      try { process.kill(environment.hostPid, 'SIGCONT'); process.kill(environment.hostPid, 'SIGTERM'); } catch {}
    }
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM');
    try { await within(closed, 8000); }
    catch { child.kill('SIGKILL'); await closed; }
    lines.close();
    if (ready?.directory) await rm(ready.directory, { recursive: true, force: true });
  });
  ready = await within(new Promise((resolve, reject) => {
    child.once('exit', () => reject(new Error('Harness startup failed')));
    lines.once('line', line => resolve(JSON.parse(line)));
  }), 35000);
  assert.equal(ready.event, 'ready');
  environment = JSON.parse(await readFile(join(ready.directory, 'environment.json'), 'utf8'));
  assert.ok(Number.isSafeInteger(environment.hostPid));
  return { child, closed, lines, ready, environment, ca: await readFile(environment.ca) };
}

async function assertStopped(harness) {
  await assert.rejects(access(harness.ready.directory));
  for (const origin of [harness.environment.accountOrigin, harness.environment.apiOrigin, harness.environment.hostOrigin]) {
    await assert.rejects(request(origin, { ca: harness.ca }));
  }
}
function request(url, { ca, method = 'GET', headers = {}, body, servername } = {}) {
  return new Promise((resolve, reject) => {
    const req = httpsRequest(url, { ca, method, headers, servername }, response => {
      const chunks = [];
      response.on('data', chunk => chunks.push(chunk));
      response.on('end', () => resolve({ status: response.statusCode, headers: response.headers,
        text: Buffer.concat(chunks).toString('utf8') }));
    });
    req.on('error', reject);
    req.setTimeout(5000, () => req.destroy(new Error('Smoke request timeout')));
    req.end(body === undefined ? undefined : JSON.stringify(body));
  });
}

test('isolated HTTPS site, native password login, legacy PKCE, host pairing and cleanup', { timeout: 60000 }, async t => {
  const child = spawn(process.execPath, [join(app, 'tool/beta/start.mjs'),
    '--backend', process.env.AGENTKIB_BACKEND_SOURCE ?? join(app, '../agentkib-backend'),
    '--agentkib', process.env.AGENTKIB_SOURCE ?? join(app, '../agentkib'),
    '--account-port', '0', '--api-port', '0', '--host-port', '0'], { stdio: ['pipe', 'pipe', 'pipe'] });
  child.stderr.resume();
  const lines = createInterface({ input: child.stdout });
  const exited = new Promise(resolve => child.once('exit', resolve));
  t.after(async () => { child.stdin.end(); await exited; lines.close(); });
  const ready = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('Harness readiness timeout')), 35000);
    child.once('exit', () => { clearTimeout(timer); reject(new Error('Harness startup failed')); });
    lines.once('line', line => { clearTimeout(timer); resolve(JSON.parse(line)); });
  });
  assert.equal(ready.event, 'ready');
  const environment = JSON.parse(await readFile(join(ready.directory, 'environment.json'), 'utf8'));
  const credentials = JSON.parse(await readFile(environment.credentials, 'utf8'));
  const ca = await readFile(environment.ca);
  assert.equal((await stat(environment.credentials)).mode & 0o777, 0o600);
  const page = await request(environment.accountOrigin, { ca });
  assert.equal(page.status, 200);
  assert.match(page.text, /app\.mjs/);
  assert.match(page.headers['content-security-policy'], /frame-ancestors 'none'/);
  assert.equal(page.headers['cache-control'], 'no-store');
  const config = await request(`${environment.accountOrigin}/config.mjs`, { ca });
  assert.equal(config.status, 200);
  assert.ok(config.text.includes(environment.apiOrigin));
  assert.ok(config.text.includes('"mobileDevelopment":true'));
  const locales = await request(`${environment.accountOrigin}/locales.mjs`, { ca });
  assert.equal(locales.status, 200);
  for (const language of ['zh-CN', 'zh-TW', 'en', 'ja']) assert.ok(locales.text.includes(language));
  await assert.rejects(request(environment.accountOrigin));
  await assert.rejects(request(environment.accountOrigin, { ca, servername: 'wrong-host.example.test' }),
    error => error.code === 'ERR_TLS_CERT_ALTNAME_INVALID');

  const webHeaders = { origin: environment.accountOrigin, 'content-type': 'application/json', 'x-agentkib-request': '1' };
  const api = (path, args = {}) => request(`${environment.apiOrigin}${path}`, { ca, ...args });
  const login = await api('/v1/auth/login', { method: 'POST', headers: webHeaders,
    body: { username: credentials.username, password: credentials.password } });
  assert.equal(login.status, 200);
  assert.ok(login.headers['set-cookie'][0].includes('Secure; HttpOnly; SameSite=Strict'));
  const cookie = login.headers['set-cookie'][0].split(';')[0];
  const profile = await api('/v1/account', { headers: { ...webHeaders, cookie } });
  assert.equal(profile.status, 200);
  const preflight = await api('/v1/account', { method: 'OPTIONS', headers: {
    origin: environment.accountOrigin, 'access-control-request-method': 'GET',
    'access-control-request-headers': 'x-agentkib-request' } });
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers['access-control-allow-origin'], environment.accountOrigin);
  const wrongOrigin = await api('/v1/account', { headers: { ...webHeaders, cookie, origin: 'https://wrong-origin.example.test' } });
  assert.equal(wrongOrigin.status, 403);
  const verifier = randomBytes(32).toString('base64url');
  const state = randomBytes(32).toString('base64url');
  const clientId = 'agentkib-mobile-ios-dev';
  const redirectUri = 'com.agentkib.mobile.dev://auth/callback';
  const authorize = await api('/v1/auth/native/authorize', { method: 'POST', headers: { ...webHeaders, cookie },
    body: { clientId, redirectUri, state, codeChallenge: createHash('sha256').update(verifier).digest('base64url') } });
  assert.equal(authorize.status, 200);
  const callback = new URL(JSON.parse(authorize.text).redirectUri);
  // Do not include the callback or token responses in assertions/logs.
  assert.ok(callback.searchParams.get('state') === state);
  const exchangeBody = { grantType: 'authorization_code', clientId, redirectUri,
    code: callback.searchParams.get('code'), codeVerifier: verifier };
  const nativeHeaders = { 'content-type': 'application/json' };
  const exchange = await api('/v1/auth/token', { method: 'POST', headers: nativeHeaders, body: exchangeBody });
  assert.equal(exchange.status, 200);
  const tokens = JSON.parse(exchange.text);
  assert.equal((await api('/v1/auth/token', { method: 'POST', headers: nativeHeaders, body: exchangeBody })).status, 400);
  const refresh = await api('/v1/auth/token', { method: 'POST', headers: nativeHeaders,
    body: { grantType: 'refresh_token', clientId, refreshToken: tokens.refreshToken } });
  assert.equal(refresh.status, 200);
  const rotated = JSON.parse(refresh.text);
  assert.ok(rotated.refreshToken !== tokens.refreshToken);
  const reauth = await api('/v1/auth/reauth', { method: 'POST', headers: { ...nativeHeaders, authorization: `Bearer ${rotated.accessToken}` },
    body: { password: credentials.password } });
  assert.equal(reauth.status, 200);
  const logout = await api('/v1/auth/logout', { method: 'POST', headers: { ...nativeHeaders, authorization: `Bearer ${rotated.accessToken}` }, body: {} });
  assert.equal(logout.status, 200);
  const nativeConfig = await api(`/v1/auth/native/config?clientId=${clientId}`);
  assert.equal(nativeConfig.status, 200);
  assert.deepEqual(JSON.parse(nativeConfig.text), {
    nativePasswordAuth: true, signup: { enabled: true, requiresCode: false },
  });
  const passwordLogin = await api('/v1/auth/native/login', {
    method: 'POST', headers: nativeHeaders,
    body: { clientId, username: credentials.username, password: credentials.password },
  });
  assert.equal(passwordLogin.status, 200);
  assert.equal(passwordLogin.headers['set-cookie'], undefined);
  const passwordTokens = JSON.parse(passwordLogin.text);
  const nativeProfile = await api('/v1/account', {
    headers: { authorization: `Bearer ${passwordTokens.accessToken}` },
  });
  assert.equal(nativeProfile.status, 200);
  assert.equal((await api('/v1/auth/logout', {
    method: 'POST', headers: { ...nativeHeaders, authorization: `Bearer ${passwordTokens.accessToken}` }, body: {},
  })).status, 200);

  const hostAccess = await request(`${environment.hostOrigin}/api/web/v1/access`, { ca });
  assert.equal(hostAccess.status, 200);
  const hostState = JSON.parse(hostAccess.text);
  assert.equal(hostState.status, 'unpaired');
  const pair = await request(`${environment.hostOrigin}/api/web/v1/pair`, { ca, method: 'POST',
    headers: { origin: environment.hostOrigin, 'content-type': 'application/json',
      cookie: hostAccess.headers['set-cookie'][0].split(';')[0], 'x-csrf-token': hostState.csrfToken },
    body: { code: credentials.pairingCode, name: 'Synthetic beta smoke' } });
  assert.equal(pair.status, 200);
  child.stdin.end();
  assert.equal(await exited, 0);
  await assert.rejects(access(ready.directory));
  await assert.rejects(request(environment.accountOrigin, { ca }));
});

test('unexpected host signal exit closes every listener and deletes private state', { timeout: 60000 }, async t => {
  const harness = await launchForShutdown(t);
  process.kill(harness.environment.hostPid, 'SIGKILL');
  const result = await within(harness.closed, 8000);
  assert.deepEqual(result, { code: 1, signal: null });
  await assertStopped(harness);
});

test('pair command atomically rotates private credentials without replacing CA or service', { timeout: 60000 }, async t => {
  const harness = await launchForShutdown(t);
  const { child, lines, environment, ca } = harness;
  const before = JSON.parse(await readFile(environment.credentials, 'utf8'));
  const defines = await readFile(environment.defines);
  const output = [];
  lines.on('line', line => output.push(line));

  const confirmation = within(new Promise(resolve => lines.once('line', resolve)), 15000);
  child.stdin.write('pair\n');
  assert.ok(await confirmation === '{"event":"pair-refreshed"}', 'Only a safe pairing confirmation may reach stdout');
  const after = JSON.parse(await readFile(environment.credentials, 'utf8'));
  assert.ok(/^\d{8}$/.test(after.pairingCode), 'Expected a private eight-digit pairing code');
  assert.ok(after.pairingCode !== before.pairingCode, 'Expected the pairing code to rotate');
  assert.ok(after.username === before.username && after.password === before.password && after.hostOrigin === before.hostOrigin,
    'Refresh must preserve account identity and service origin');
  assert.equal((await stat(environment.credentials)).mode & 0o777, 0o600);
  assert.ok((await readFile(environment.ca)).equals(ca), 'Refresh must preserve the trusted CA');
  assert.ok((await readFile(environment.defines)).equals(defines), 'Refresh must not require an App rebuild');
  assert.ok(!(await readdir(harness.ready.directory)).some(name => name.startsWith('.credentials.json-')),
    'No temporary credential copy may remain');

  const hostAccess = await request(`${environment.hostOrigin}/api/web/v1/access`, { ca });
  const hostState = JSON.parse(hostAccess.text);
  const headers = { origin: environment.hostOrigin, 'content-type': 'application/json',
    cookie: hostAccess.headers['set-cookie'][0].split(';')[0], 'x-csrf-token': hostState.csrfToken };
  const pairWith = code => request(`${environment.hostOrigin}/api/web/v1/pair`, { ca, method: 'POST', headers,
    body: { code, name: 'Synthetic refresh smoke' } });
  assert.notEqual((await pairWith(before.pairingCode)).status, 200, 'Previous pairing code must be invalid');
  const paired = await pairWith(after.pairingCode);
  assert.equal(paired.status, 200);
  const approvedCookie = paired.headers['set-cookie']?.[0]?.split(';')[0] ?? headers.cookie;
  const secondConfirmation = within(new Promise(resolve => lines.once('line', resolve)), 15000);
  child.stdin.write('pair\n');
  assert.ok(await secondConfirmation === '{"event":"pair-refreshed"}', 'Repeated refresh must emit only safe confirmation');
  const refreshedAgain = JSON.parse(await readFile(environment.credentials, 'utf8'));
  assert.ok(refreshedAgain.pairingCode !== after.pairingCode, 'Every successful refresh must update private credentials');
  const retainedAccess = await request(`${environment.hostOrigin}/api/web/v1/access`, { ca, headers: { cookie: approvedCookie } });
  assert.equal(JSON.parse(retainedAccess.text).status, 'approved');

  // Only literal pair reaches the child; arbitrary input is never reflected.
  const rejected = within(new Promise(resolve => child.stderr.once('data', resolve)), 5000);
  child.stdin.write('pair do-not-echo-this-input\n');
  assert.ok(String(await rejected).includes('Unknown command.'), 'Expected a controlled command rejection');
  const unchanged = JSON.parse(await readFile(environment.credentials, 'utf8'));
  assert.ok(unchanged.pairingCode === refreshedAgain.pairingCode, 'Invalid commands must not rotate credentials');
  assert.ok(output.every(line => line === '{"event":"pair-refreshed"}'), 'No private child output may reach stdout');

  child.stdin.end();
  assert.deepEqual(await within(harness.closed, 8000), { code: 0, signal: null });
  await assertStopped(harness);
});

test('repeated stop signals await the same child cleanup before exiting', { timeout: 60000 }, async t => {
  const harness = await launchForShutdown(t);
  // Pause the fixture so EOF cannot complete immediately. This makes the race
  // deterministic and exercises the bounded forced-stop fallback as well.
  process.kill(harness.environment.hostPid, 'SIGSTOP');
  harness.child.kill('SIGTERM');
  await delay(100);
  harness.child.kill('SIGTERM');
  harness.child.kill('SIGINT');
  await delay(100);
  assert.equal(harness.child.exitCode, null);
  assert.equal(harness.child.signalCode, null);
  const result = await within(harness.closed, 8000);
  assert.deepEqual(result, { code: 0, signal: null });
  await assertStopped(harness);
});
