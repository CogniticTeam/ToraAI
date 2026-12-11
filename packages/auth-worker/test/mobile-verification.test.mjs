import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { pbkdf2Sync } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { runInNewContext } from 'node:vm';
import { POLICY_URL, POLICY_VERSION } from '../src/enforcement.js';

// Load the real Worker with the same text imports Wrangler supplies.
const textImports = registerHooks({ load(url, context, next) {
  if (/\.(html|sql)$/.test(url)) return { format: 'module', shortCircuit: true,
    source: `export default ${JSON.stringify(readFileSync(new URL(url), 'utf8'))}` };
  return next(url, context);
} });
after(() => textImports.deregister());
const { default: worker } = await import('../src/index.js?mobile-verification-tests');
const origin = 'https://api.cogniticteam.com';
const publicSitekey = '0x4AAAAAAE2FjA84FfwMA5BX';
const page = (query = '', env = {}, headers = {}) => worker.fetch(
  new Request(origin + '/auth/mobile/verification' + query, { headers }), env, {},
);
async function htmlPage(query = '', env = {}, headers = {}) {
  const response = await page(query, env, headers);
  assert.equal(response.status, 200, await response.clone().text());
  return response.text();
}

// Execute the returned page, not a second copy of its state machine. The API is
// a controlled fixture: these tests do not solve or bypass a real challenge.
function browser(html, { bridge = true, bridgeThrows = false, subframe = false } = {}) {
  const scripts = [...html.matchAll(/<script nonce="([^"]+)">([\s\S]*?)<\/script>/g)];
  assert.equal(scripts.length, 1);
  const elements = new Map();
  const events = [], loadedScripts = [], timers = new Map(), rendered = [], removed = [], logs = [];
  let timerId = 0;
  const element = () => ({
    textContent: '', hidden: false, listeners: new Map(), children: [],
    addEventListener(type, listener) { this.listeners.set(type, listener); },
    replaceChildren(...children) { this.children = children; },
    remove() { this.removed = true; },
  });
  for (const id of ['verification-widget', 'verification-status', 'verification-retry']) elements.set(id, element());
  const document = {
    currentScript: { nonce: scripts[0][1] },
    getElementById: id => elements.get(id),
    createElement(tag) { assert.equal(tag, 'script'); return element(); },
    head: { appendChild(script) { loadedScripts.push(script); } },
  };
  const window = {};
  window.self = window;
  window.top = subframe ? {} : window;
  if (bridge) window.webkit = { messageHandlers: { coveyVerification: { postMessage(value) {
    if (bridgeThrows) throw Error('Native handler unavailable');
    events.push(JSON.parse(JSON.stringify(value)));
  } } } };
  const api = {
    render(node, options) { const id = 'widget-' + rendered.length; rendered.push({ node, options, id }); return id; },
    remove(id) { removed.push(id); },
  };
  runInNewContext(scripts[0][2], {
    window, document,
    console: Object.fromEntries(['log', 'warn', 'error', 'info', 'debug'].map(level => [level, (...args) => logs.push(args)])),
    setTimeout(callback, delay) { const id = ++timerId; timers.set(id, { callback, delay }); return id; },
    clearTimeout(id) { timers.delete(id); },
  });
  return {
    window, events, loadedScripts, timers, rendered, removed, logs, api,
    status: elements.get('verification-status'), retry: elements.get('verification-retry'),
    ready() { window.turnstile = api; window.toraMobileVerificationReady(); return rendered.at(-1)?.options; },
    clickRetry() { elements.get('verification-retry').listeners.get('click')(); },
    timeout() { const [id, timer] = [...timers.entries()].find(([, timer]) => timer.delay === 20_000) || []; assert.ok(timer); timers.delete(id); timer.callback(); },
  };
}

function assertTokenHidden(client, token) {
  assert.ok(!client.status.textContent.includes(token));
  assert.ok(!JSON.stringify(client.loadedScripts.map(script => ({ src: script.src, text: script.textContent }))).includes(token));
  assert.deepEqual(client.logs, []);
  assert.equal(Object.hasOwn(client.window, 'token'), false);
}

test('Cold Worker serves the public mobile page before any D1 or secret access', async () => {
  const env = {
    get DB() { throw Error('The verification page must not initialize D1'); },
    get TURNSTILE_SECRET() { throw Error('The verification page must not read secrets'); },
  };
  const response = await page('', env);
  assert.equal(response.status, 200, await response.clone().text());
  assert.match(response.headers.get('content-type'), /^text\/html; charset=utf-8$/);
  const html = await response.text();
  const client = browser(html);
  const options = client.ready();
  assert.equal(options.sitekey, publicSitekey);
  assert.equal(options.action, 'login');
  assert.equal(options.theme, 'light');
  assert.equal(options['response-field'], false);
  assert.equal(options.retry, 'never');
  assert.equal(options['refresh-expired'], 'never');
  assert.equal(options['refresh-timeout'], 'never');
  assert.equal(client.events.length, 0);
});

test('Every supported action/theme reaches the real widget, including a validated sitekey override', async () => {
  for (const action of ['login', 'register', 'free_trial']) for (const theme of ['light', 'dark']) {
    const client = browser(await htmlPage(`?action=${action}&theme=${theme}`));
    const options = client.ready();
    assert.equal(options.action, action);
    assert.equal(options.theme, theme);
  }
  for (const sitekey of ['0x4' + 'B'.repeat(21), '1x00000000000000000000AA']) {
    const options = browser(await htmlPage('', { TURNSTILE_SITE_KEY: sitekey })).ready();
    assert.equal(options.sitekey, sitekey);
  }
});

test('Unknown, duplicate, empty and injected query values fail without reflection or DB access', async () => {
  const injection = '\"><script>alert("injected-mobile-marker")</script>';
  const env = { get DB() { throw Error('Unexpected D1 access'); } };
  for (const query of [
    '?action=reset', '?action=LOGIN', '?action=', '?theme=auto', '?theme=', '?theme=Dark',
    '?action=login&action=register', '?theme=light&theme=dark', '?action[]=login',
    '?token=never-reflect-this-token', '?redirect=https://untrusted.invalid', '?callback=untrusted',
    '?sitekey=' + publicSitekey, '?action=' + encodeURIComponent(injection), '?theme=' + encodeURIComponent(injection),
    '?action=%0Alogin', '?theme=light%00',
  ]) {
    const response = await page(query, env);
    assert.equal(response.status, 400, query);
    const body = await response.text();
    assert.ok(!body.includes('injected-mobile-marker'));
    assert.ok(!body.includes('never-reflect-this-token'));
    assert.ok(!body.includes('untrusted.invalid'));
    assert.equal(response.headers.get('cache-control'), 'no-store');
  }
  for (const method of ['POST', 'PUT', 'HEAD', 'OPTIONS']) {
    const response = await worker.fetch(new Request(origin + '/auth/mobile/verification', { method }), env, {});
    assert.equal(response.status, 405, method);
    assert.equal(response.headers.get('allow'), 'GET');
    assert.equal(response.headers.get('access-control-allow-origin'), null);
  }
});

test('Malformed sitekey configuration fails closed without injecting env values', async () => {
  for (const sitekey of ['', null, 42, {}, [], publicSitekey + '\n', 'https://untrusted.invalid',
    publicSitekey + '\"><script>env-injection-marker</script>', '1x0000000000000000000000000000000AA']) {
    const response = await page('', { TURNSTILE_SITE_KEY: sitekey });
    assert.equal(response.status, 503);
    const body = await response.text();
    assert.ok(!body.includes('env-injection-marker'));
    assert.ok(!body.includes('untrusted.invalid'));
    assert.ok(!body.includes('1x0000000000000000000000000000000AA'));
  }
});

test('Nonce CSP is restrictive, unique, permits normal challenge frames and never contains credentials', async () => {
  const secret = 'server-only-turnstile-secret-marker';
  const bearer = 'native-session-do-not-reflect';
  const env = { TURNSTILE_SECRET: secret, RESEND_API_KEY: 'private-mail-secret', ADMIN_TOKEN: 'private-admin-secret' };
  const response = await page('', env, { authorization: 'Bearer ' + bearer, cookie: 'token=cookie-secret-marker' });
  const html = await response.text();
  const csp = response.headers.get('content-security-policy');
  const nonce = csp.match(/script-src 'nonce-([a-f0-9]{36})' https:\/\/challenges\.cloudflare\.com(?:;|$)/)?.[1];
  assert.ok(nonce, csp);
  assert.match(html, new RegExp(`<script nonce="${nonce}">`));
  assert.match(html, new RegExp(`<style nonce="${nonce}">`));
  for (const directive of ["default-src 'none'", `style-src 'nonce-${nonce}'`,
    'frame-src https://challenges.cloudflare.com about:', 'connect-src https://challenges.cloudflare.com',
    "base-uri 'none'", "object-src 'none'", "form-action 'none'", "frame-ancestors 'none'"]) assert.ok(csp.includes(directive), directive);
  assert.doesNotMatch(csp, /unsafe-inline|unsafe-eval|strict-dynamic|\*|data:|http:/);
  assert.doesNotMatch(csp, /(?:^|;)\s*sandbox(?:\s|;)/);
  assert.equal(response.headers.get('cross-origin-embedder-policy'), null);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(response.headers.get('referrer-policy'), 'no-referrer');
  assert.equal(response.headers.get('x-frame-options'), 'DENY');
  assert.equal(response.headers.get('cross-origin-resource-policy'), 'same-origin');
  assert.equal(response.headers.get('access-control-allow-origin'), null);
  assert.match(response.headers.get('permissions-policy'), /camera=\(\)/);
  for (const value of [secret, bearer, env.RESEND_API_KEY, env.ADMIN_TOKEN, 'cookie-secret-marker']) {
    assert.ok(!html.includes(value));
    assert.ok(![...response.headers.values()].join(' ').includes(value));
  }
  assert.ok(!csp.includes(publicSitekey));
  assert.doesNotMatch(html, /<a\b|<form\b|<input\b|window\.open|location\.|localStorage|sessionStorage|addEventListener\(['"]message/);
  const nextCSP = (await page()).headers.get('content-security-policy');
  assert.notEqual(nextCSP, csp);
  const client = browser(html);
  assert.equal(client.loadedScripts.length, 1);
  assert.equal(client.loadedScripts[0].src, 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=toraMobileVerificationReady');
  assert.equal(client.loadedScripts[0].nonce, nonce);
});

test('Only the main-page widget success callback sends a verified token to the native bridge', async () => {
  const html = await htmlPage();
  const client = browser(html);
  const options = client.ready();
  const token = 'fixture-turnstile-proof-only-for-bridge-test';
  options.callback(token);
  assert.deepEqual(client.events, [{ status: 'verified', token }]);
  assert.match(client.status.textContent, /验证已完成/);
  assert.equal(client.retry.hidden, true);
  assertTokenHidden(client, token);
  const framed = browser(html, { subframe: true });
  assert.deepEqual(framed.loadedScripts, []);
  assert.deepEqual(framed.events, []);
  for (const invalid of ['', null, 42, {}, 'x'.repeat(2049)]) {
    const invalidClient = browser(html);
    invalidClient.ready().callback(invalid);
    assert.deepEqual(invalidClient.events, [{ status: 'error' }]);
    assert.equal(invalidClient.retry.hidden, false);
  }
});

test('Expiration, widget error and timeout invalidate proof; retry rejects all stale callbacks', async () => {
  const html = await htmlPage();
  for (const [callback, status] of [['expired-callback', 'expired'], ['error-callback', 'error'], ['timeout-callback', 'error']]) {
    const client = browser(html);
    const options = client.ready();
    options.callback('old-fixture-proof');
    options[callback]('private-error-code');
    assert.deepEqual(client.events, [{ status: 'verified', token: 'old-fixture-proof' }, { status }]);
    assert.equal(client.retry.hidden, false);
    assertTokenHidden(client, 'old-fixture-proof');
    assert.ok(!client.status.textContent.includes('private-error-code'));
    options.callback('stale-fixture-proof');
    assert.equal(client.events.length, 2);
    client.clickRetry();
    assert.deepEqual(client.events.at(-1), { status: 'expired' });
    assert.deepEqual(client.removed, ['widget-0']);
    const retried = client.rendered.at(-1).options;
    retried.callback('new-fixture-proof');
    options['expired-callback']();
    assert.deepEqual(client.events.at(-1), { status: 'verified', token: 'new-fixture-proof' });
    assertTokenHidden(client, 'new-fixture-proof');
  }
});

test('Script network failure, load timeout and render errors expose real failure and a working retry', async () => {
  const html = await htmlPage();
  for (const failure of ['network', 'timeout']) {
    const client = browser(html);
    if (failure === 'network') client.loadedScripts[0].onerror();
    else client.timeout();
    assert.deepEqual(client.events, [{ status: 'error' }]);
    assert.equal(client.retry.hidden, false);
    assert.match(client.status.textContent, /加载失败|加载超时/);
    assert.equal(client.timers.size, 0);
    client.window.toraMobileVerificationReady();
    assert.equal(client.rendered.length, 0);
    client.clickRetry();
    assert.equal(client.loadedScripts.length, 2);
    client.ready().callback('retry-fixture-proof');
    assert.deepEqual(client.events.at(-1), { status: 'verified', token: 'retry-fixture-proof' });
    assert.equal(client.timers.size, 0);
  }
  const client = browser(html);
  client.api.render = () => { throw Error('Render unavailable'); };
  client.ready();
  assert.deepEqual(client.events, [{ status: 'error' }]);
  assert.equal(client.retry.hidden, false);
});

test('Ordinary browsers and unavailable native handlers still show honest state, never proof', async () => {
  const html = await htmlPage();
  for (const settings of [{ bridge: false }, { bridgeThrows: true }]) {
    const client = browser(html, settings);
    const options = client.ready();
    options.callback('browser-only-fixture-proof');
    assert.match(client.status.textContent, /验证已完成/);
    options['expired-callback']();
    assert.match(client.status.textContent, /过期/);
    assert.equal(client.retry.hidden, false);
    assert.deepEqual(client.events, []);
    assertTokenHidden(client, 'browser-only-fixture-proof');
  }
});

function database() {
  const sqlite = new DatabaseSync(':memory:');
  const DB = { prepare(sql) {
    const statement = args => ({
      bind: (...values) => statement(values),
      first: async () => sqlite.prepare(sql).get(...args) || null,
      all: async () => ({ results: sqlite.prepare(sql).all(...args) }),
      run: async () => { const result = sqlite.prepare(sql).run(...args); return { meta: { changes: result.changes, last_row_id: Number(result.lastInsertRowid) } }; },
    });
    return statement([]);
  }, exec: async sql => sqlite.exec(sql), async batch(statements) {
    sqlite.exec('BEGIN');
    try { const result = []; for (const statement of statements) result.push(await statement.run()); sqlite.exec('COMMIT'); return result; }
    catch (error) { sqlite.exec('ROLLBACK'); throw error; }
  } };
  return { sqlite, DB };
}

test('Real /auth/me keeps stable numeric ids and prior fields; login no longer needs Captcha or grants trial proof', async t => {
  const { sqlite, DB } = database();
  t.after(() => sqlite.close());
  const env = { DB, TURNSTILE_SECRET: 'fixture-server-only-secret', TURNSTILE_HOSTNAMES: 'api.cogniticteam.com' };
  const ctx = { waitUntil(promise) { promise.catch(() => {}); } };
  const health = await worker.fetch(new Request(origin + '/health'), env, ctx);
  assert.equal(health.status, 200, await health.clone().text());
  const salt = '0102030405060708090a0b0c0d0e0f10';
  const hash = pbkdf2Sync('correct-fixture-password', Buffer.from(salt, 'hex'), 100_000, 32, 'sha256').toString('hex');
  sqlite.prepare('INSERT INTO users(id,email,username,salt,hash,created_at) VALUES(?,?,?,?,?,?)').run(37, 'one@fixture.invalid', 'one', salt, hash, '2026-11-01T00:00:00Z');
  sqlite.prepare('INSERT INTO users(id,email,username,salt,hash,created_at,avatar,banned,ban_reason) VALUES(?,?,?,?,?,?,?,?,?)').run(84, 'two@fixture.invalid', 'two', salt, hash, '2026-11-02T00:00:00Z', 'data:image/png;base64,fixture', 1, 'fixture ban');
  for (const [token, id, expiry] of [['one-session', 37, Date.now() + 60_000], ['two-session', 84, Date.now() + 60_000], ['expired-session', 37, 1]]) {
    sqlite.prepare('INSERT INTO sessions(token,user_id,expires_at) VALUES(?,?,?)').run(token, id, expiry);
  }
  const columns = sqlite.prepare('PRAGMA table_info(users)').all();
  const me = (token, query = '') => worker.fetch(new Request(origin + '/auth/me' + query, { headers: token ? { authorization: 'Bearer ' + token } : {} }), env, ctx);
  const first = await (await me('one-session')).json();
  assert.deepEqual(first, {
    id: 37, email: 'one@fixture.invalid', username: 'one', createdAt: '2026-11-01T00:00:00Z', avatar: null,
    banned: false, banReason: '', manualBanned: false,
    enforcement: { banned: false, limited: false, observation: false, permanent: false, banUntil: null, limitedUntil: null,
      observationUntil: null, case: null, policyVersion: POLICY_VERSION, policyURL: POLICY_URL },
  });
  const second = await (await me('two-session')).json();
  assert.equal(second.id, 84);
  assert.equal(typeof second.id, 'number');
  assert.equal(second.banned, true);
  assert.equal(second.manualBanned, true);
  assert.equal(second.banReason, 'fixture ban');
  assert.equal(second.avatar, 'data:image/png;base64,fixture');
  assert.deepEqual(Object.keys(second).sort(), Object.keys(first).sort());
  for (const token of ['', 'invalid-session', 'expired-session']) assert.equal((await me(token)).status, 401);
  assert.equal((await me('', '?token=one-session')).status, 401);
  assert.equal(sqlite.prepare("SELECT token FROM sessions WHERE token='expired-session'").get(), undefined);

  const login = proof => worker.fetch(new Request(origin + '/auth/login', { method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ account: 'one@fixture.invalid', password: 'correct-fixture-password', 'cf-turnstile-response': proof }) }), env, ctx);
  t.mock.method(globalThis, 'fetch', async () => { throw Error('Login must not call siteverify'); });
  const signedIn = await login(undefined);
  assert.equal(signedIn.status, 200);
  const account = await signedIn.json();
  assert.deepEqual(Object.keys(account).sort(), ['token', 'email', 'username', 'createdAt', 'avatar'].sort());
  assert.equal((await (await me(account.token)).json()).id, 37);
  const verification = await worker.fetch(new Request(origin + '/auth/human-verification', { headers: { authorization: 'Bearer ' + account.token } }), env, ctx);
  assert.deepEqual(await verification.json(), { required: true, verified: false, expiresAt: null });
  assert.equal((await login('ignored-not-a-proof')).status, 200);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM human_verification_sessions').get().n, 0);
  sqlite.prepare('UPDATE users SET email=?,username=?,avatar=? WHERE id=37').run('renamed@fixture.invalid', 'renamed', 'data:image/png;base64,changed');
  const renamed = await (await me('one-session')).json();
  assert.equal(renamed.id, 37);
  assert.equal(renamed.email, 'renamed@fixture.invalid');
  assert.equal(renamed.username, 'renamed');
  assert.equal(renamed.avatar, 'data:image/png;base64,changed');
  assert.deepEqual(sqlite.prepare('PRAGMA table_info(users)').all(), columns);
});
