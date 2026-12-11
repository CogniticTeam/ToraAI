import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { registerHooks } from 'node:module';
import { readFileSync } from 'node:fs';
import { handleAdminPoll } from '../src/polls.js';
import { digest } from '../src/auth-security.js';

// Match Wrangler's text imports without starting a worker or accessing production.
registerHooks({ load(url, context, next) {
  if (/\.(html|sql)$/.test(url)) return { format: 'module', shortCircuit: true,
    source: `export default ${JSON.stringify(readFileSync(new URL(url), 'utf8'))}` };
  return next(url, context);
} });

function database() {
  const sqlite = new DatabaseSync(':memory:');
  const DB = { prepare(sql) {
    const statement = args => ({
      bind: (...values) => statement(values),
      first: async () => sqlite.prepare(sql).get(...args) || null,
      all: async () => ({ results: sqlite.prepare(sql).all(...args) }),
      run: async () => { const result = sqlite.prepare(sql).run(...args); return { meta: { ...result, last_row_id: Number(result.lastInsertRowid) } }; },
    });
    return statement([]);
  }, exec: async sql => sqlite.exec(sql), async batch(statements) {
    sqlite.exec('BEGIN');
    try { const results = []; for (const statement of statements) results.push(await statement.run()); sqlite.exec('COMMIT'); return results; }
    catch (error) { sqlite.exec('ROLLBACK'); throw error; }
  } };
  return { sqlite, DB };
}
const request = (path, data) => new Request('https://fixture.invalid' + path, {
  method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(data),
});

test('geo returns a fresh country independently of the account database', async () => {
  const { default: worker } = await import('../src/index.js?geo-readiness');
  const IP_COUNTRY = { async fetch(url) {
    const address = new URL(url).searchParams.get('ip');
    return Response.json({ country: { '114.114.114.114': 'CN', '203.186.0.1': 'HK' }[address] ?? null });
  }};
  for (const [address, country] of [['114.114.114.114', 'CN'], ['203.186.0.1', 'HK'], ['', null]]) {
    const res = await worker.fetch(new Request('https://fixture.invalid/geo?country=CN', {
      headers: { 'x-forwarded-for': '192.0.2.1,' + address, 'cf-ipcountry': 'CN' },
    }), { IP_COUNTRY });
    assert.equal(res.status, 200);
    assert.equal(res.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await res.json(), { country, regionalRouting: false });
  }
  const failed = await worker.fetch(new Request('https://fixture.invalid/geo'), {
    IP_COUNTRY: { fetch() { throw new Error('lookup unavailable'); } },
  });
  assert.equal(failed.status, 503);
  assert.equal((await failed.json()).country, null);
});

test('an old mobile plugin OAuth callback no longer redirects into Covey', async t => {
  const { sqlite, DB } = database();
  t.after(() => sqlite.close());
  const { default: worker } = await import('../src/index.js?retired-mobile-plugins');
  const callback = new URL('https://fixture.invalid/mobile/plugins/gmail/callback');
  callback.search = new URLSearchParams({ state: 'a'.repeat(64), code: 'retired-plugin-fixture' });
  const response = await worker.fetch(new Request(callback), { DB });
  assert.equal(response.status, 401);
  assert.equal(response.headers.get('location'), null);
});

test('the rotated admin digest accepts only the new passphrase and bounds the authentication budget', async t => {
  const { sqlite, DB } = database();
  t.after(() => sqlite.close());
  const { default: worker } = await import('../src/index.js?admin-digest');
  const key = 'Fixture987';
  const env = { DB, ADMIN_TOKEN_SHA256: await digest(key), ADMIN_TOKEN: 'retired-admin-token' };
  const invoke = candidate => worker.fetch(new Request('https://fixture.invalid/admin/users', {
    headers: { authorization: 'Bearer ' + candidate, 'cf-connecting-ip': '192.0.2.51' },
  }), env);
  assert.equal((await invoke('retired-admin-token')).status, 401);
  assert.equal((await invoke(key)).status, 200);
  sqlite.prepare('UPDATE auth_flow_limits SET total=120 WHERE id=?').run(await digest('admin-auth:192.0.2.51'));
  assert.equal((await invoke(key)).status, 429);
});

test('批量删除只删除所选且已过期的投票，单选、混合选择和归档顺序正确', async t => {
  const { sqlite, DB } = database(); t.after(() => sqlite.close());
  sqlite.exec('CREATE TABLE users (id INTEGER PRIMARY KEY);');
  sqlite.exec(readFileSync(new URL('../migrations/0001_polls.sql', import.meta.url), 'utf8'));
  const now = Date.now();
  const add = (id, end) => sqlite.prepare("INSERT INTO polls(id,start_at,end_at,status,created_at,updated_at) VALUES(?,?,?,'published',?,?)").run(id, now - 10000, end, now, now);
  add('single', now - 1); add('expired-one', now - 1); add('future-one', now + 86400000); add('expired-last', now - 1); add('not-selected', now - 1);
  const invoke = async (ids, action = 'delete-expired') => {
    const req = request('/admin/polls/bulk', { ids, action });
    return (await handleAdminPoll(req, { DB }, new URL(req.url))).json();
  };
  assert.equal((await invoke(['single'])).changed, 1);
  assert.equal((await invoke(['expired-one', 'future-one', 'expired-last'])).changed, 2);
  assert.equal(sqlite.prepare("SELECT deleted_at FROM polls WHERE id='future-one'").get().deleted_at, null);
  assert.equal(sqlite.prepare("SELECT deleted_at FROM polls WHERE id='not-selected'").get().deleted_at, null);
  assert.equal((await invoke(['future-one'], 'archive')).changed, 1);
});

test('注册不再依赖 Turnstile，但无效输入不消费邮件码；邮箱大小写共享密码锁定', async t => {
  const { sqlite, DB } = database(); t.after(() => sqlite.close());
  const { default: worker } = await import('../src/index.js?review-regression');
  const env = { DB, ADMIN_TOKEN: 'test-admin-only', TURNSTILE_SECRET: 'fixture-only', TURNSTILE_HOSTNAMES: 'fixture.invalid' };
  const ctx = { waitUntil(promise) { promise.catch(() => {}); } };
  const health = await worker.fetch(new Request('https://fixture.invalid/health'), env, ctx);
  assert.equal(health.status, 200, await health.text());
  const email = 'review@example.invalid';
  sqlite.prepare('INSERT INTO verification_codes (email,code,expires_at,sent_at,attempts) VALUES(?,?,?,?,0)').run(email, '123456', Date.now() + 600000, Date.now());
  let verificationCalls = 0;
  t.mock.method(globalThis, 'fetch', async () => {
    verificationCalls++;
    throw Error('Login and signup must not call any external verification service');
  });
  const input = { email, username: 'fixture-user', password: 'fixture-pass-123', code: '123456' };
  for (const invalid of [{email:'invalid'}, {username:'!'}, {password:'short'}]) {
    const response = await worker.fetch(request('/auth/register', { ...input, ...invalid }), env, ctx);
    assert.equal(response.status, 400);
    assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM verification_codes').get().n, 1);
    assert.equal(sqlite.prepare('SELECT attempts FROM verification_codes').get().attempts, 0);
  }
  const registered = await worker.fetch(request('/auth/register', input), env, ctx);
  assert.equal(registered.status,200);
  const registeredAccount=await registered.json();
  const verification=await worker.fetch(new Request('https://fixture.invalid/auth/human-verification',{headers:{authorization:'Bearer '+registeredAccount.token}}),env,ctx);
  assert.equal(verification.status,200);assert.equal((await verification.json()).verified,false);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM verification_codes').get().n, 0);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM human_verification_sessions').get().n, 0);
  assert.equal(verificationCalls, 0);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM quota_reset_cards').get().n,0);
  for(const path of ['/admin/quota/cancel-subscription','/admin/quota/new-user-cards']){
    const response=await worker.fetch(request(path,{scope:'all',enabled:false}),env,ctx);
    assert.equal(response.status,401);
  }
  assert.equal((await worker.fetch(new Request('https://fixture.invalid/admin/quota/new-user-cards'),env,ctx)).status,401);
  const settings=await worker.fetch(new Request('https://fixture.invalid/admin/quota/new-user-cards',{headers:{authorization:'Bearer test-admin-only'}}),env,ctx);
  assert.equal(settings.status,404);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM quota_reset_cards').get().n,0);
  const login = account => worker.fetch(request('/auth/login', { account, password: 'wrong-password' }), env, ctx);
  for (let i = 0; i < 5; i++) assert.equal((await login(email)).status, 401);
  assert.equal((await login(email.toUpperCase())).status, 429);
  assert.equal((await login('Review@Example.Invalid')).status, 429);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM login_attempts').get().n, 1);
});

test('云端模型同步保留协议并允许同一模型使用不同 OpenAI 协议', async t => {
  const { sqlite, DB } = database(); t.after(() => sqlite.close());
  const { default: worker } = await import('../src/index.js?model-protocols');
  const env = { DB };
  await worker.fetch(new Request('https://fixture.invalid/health'), env);
  sqlite.prepare('INSERT INTO users (id,email,salt,hash,created_at) VALUES (1,?,?,?,?)').run('models@example.invalid', 'salt', 'hash', new Date().toISOString());
  sqlite.prepare('INSERT INTO sessions (token,user_id,expires_at) VALUES (?,?,?)').run('fixture-token', 1, Date.now() + 600000);
  const headers = { authorization: 'Bearer fixture-token' };
  const post = async body => {
    const req = new Request('https://fixture.invalid/models', {
      method: 'POST', headers: { ...headers, 'content-type': 'application/json' }, body: JSON.stringify(body)
    });
    const response = await worker.fetch(req, env);
    assert.equal(response.status, 200, await response.text());
  };
  await post({ provider: 'openai', label: 'OpenAI', model: 'gpt-4o-mini', protocol: 'openai_chat', baseURL: 'https://api.openai.com/v1', apiKey: 'key' });
  await post({ provider: 'openai', label: 'OpenAI', model: 'gpt-4o-mini', protocol: 'openai_responses', baseURL: 'https://api.openai.com/v1', apiKey: 'key' });
  await post({ provider: 'google', label: 'Google', model: 'gemini-2.5-flash', protocol: 'gemini_generate', baseURL: 'https://generativelanguage.googleapis.com/v1beta', apiKey: 'key' });
  const response = await worker.fetch(new Request('https://fixture.invalid/models', { headers }), env);
  const { models } = await response.json();
  assert.equal(models.length, 3);
  assert.deepEqual(models.filter(model => model.model === 'gpt-4o-mini').map(model => model.protocol).sort(), ['openai_chat', 'openai_responses']);
  assert.equal(models.find(model => model.provider === 'google').protocol, 'gemini_generate');
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM user_models').get().n, 3);
});
