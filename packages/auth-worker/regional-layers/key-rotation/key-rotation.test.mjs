import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { randomBytes } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { handleAdminKeyRotation, isAdminKeyRotationPath, officialSecret, mobileModelsWithKeys, channelApiKey } from './tora-key-rotation.mjs';

// Same shape as the live catalog: managed channels reference env names, one channel is switched off.
const DOC = {
  channels: [
    { id: 'shuliuyun_api_key', name: '枢流云 Gemini', url: 'https://shuliuyun.com/v1/chat/completions', protocol: 'chat', adapter: 'openai', secretRef: 'SHULIUYUN_API_KEY', enabled: false },
    { id: 'deepseek_api_key', name: 'DeepSeek', url: 'https://api.deepseek.com/v1/chat/completions', protocol: 'chat', adapter: 'openai', secretRef: 'DEEPSEEK_API_KEY', enabled: true },
  ],
  models: [
    { id: 'gemini-3.8-flash', channelId: 'shuliuyun_api_key', enabled: false, deleted: true, rates: { input: 1, cached: 1, output: 1 } },
    { id: 'deepseek-flash', channelId: 'deepseek_api_key', enabled: true, rates: { input: 1, cached: 1, output: 1 } },
  ],
};
const ENV_KEY = 'env-deepseek-synthetic', NEW_KEY = 'rotated-deepseek-synthetic', THIRD = 'third-deepseek-synthetic';

function fixture(t) {
  const sqlite = new DatabaseSync(':memory:'); t.after(() => sqlite.close());
  sqlite.exec(`CREATE TABLE official_model_catalog (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL, document TEXT NOT NULL, write_id TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL);
    CREATE TABLE official_catalog_audit (id TEXT PRIMARY KEY, revision INTEGER NOT NULL, action TEXT NOT NULL, target TEXT NOT NULL, detail TEXT NOT NULL, created_at INTEGER NOT NULL);`);
  sqlite.prepare('INSERT INTO official_model_catalog VALUES (1, 4, ?, \'\', 0)').run(JSON.stringify(DOC));
  const DB = { prepare(sql) { const bind = (...args) => ({ run: () => ({ meta: { changes: sqlite.prepare(sql).run(...args).changes } }), first: () => sqlite.prepare(sql).get(...args) ?? null }); return { ...bind(), bind }; },
    async batch(statements) { sqlite.exec('BEGIN'); try { const results = statements.map(statement => statement.run()); sqlite.exec('COMMIT'); return results; } catch (e) { sqlite.exec('ROLLBACK'); throw e; } } };
  const env = { DB, DEEPSEEK_API_KEY: ENV_KEY, MODEL_CATALOG_ENCRYPTION_KEY: randomBytes(32).toString('base64') };
  const revision = () => sqlite.prepare('SELECT revision FROM official_model_catalog').get().revision;
  const call = (path, method, body = {}) => handleAdminKeyRotation(new Request('https://api.test/admin/' + path, { method, ...(method === 'GET' ? {} : { body: JSON.stringify({ revision: revision(), ...body }) }) }), env);
  const doc = () => JSON.parse(sqlite.prepare('SELECT document FROM official_model_catalog').get().document);
  return { sqlite, env, call, doc };
}
const rotate = (f, key) => f.call('model-channels/deepseek_api_key', 'PATCH', { apiKey: key });
const rollback = f => f.call('model-channels/deepseek_api_key/rollback-key', 'POST');

test('rotate, roll back and roll forward; speech and iOS keys follow the channel', async t => {
  const f = fixture(t);
  const ios = [{ id: 'deepseek-v4-pro', secret: 'DEEPSEEK_API_KEY', channel: { enabled: true, secretRef: 'DEEPSEEK_API_KEY' } }, { id: 'gpt-6.1-sol', secret: 'TORA_IOS_OPENAI_API_KEY', channel: { enabled: true, secretRef: 'TORA_IOS_OPENAI_API_KEY' } }];
  const iosKey = async () => { const [model] = await mobileModelsWithKeys(f.env, ios); return channelApiKey(f.env, model.channel); };
  assert.equal(await officialSecret(f.env, 'DEEPSEEK_API_KEY'), ENV_KEY);
  assert.equal(await iosKey(), ENV_KEY);
  assert.equal((await rotate(f, NEW_KEY)).status, 200);
  assert.equal(await officialSecret(f.env, 'DEEPSEEK_API_KEY'), NEW_KEY);
  assert.equal(await iosKey(), NEW_KEY);
  const back = await rollback(f); assert.equal(back.status, 200);
  assert.equal((await back.json()).channels.find(channel => channel.id === 'deepseek_api_key').previousKeySet, true);
  assert.equal(await officialSecret(f.env, 'DEEPSEEK_API_KEY'), ENV_KEY);
  assert.equal((await rollback(f)).status, 200);
  assert.equal(await officialSecret(f.env, 'DEEPSEEK_API_KEY'), NEW_KEY);
  assert.equal((await rotate(f, THIRD)).status, 200);
  assert.equal((await rollback(f)).status, 200);
  assert.equal(await officialSecret(f.env, 'DEEPSEEK_API_KEY'), NEW_KEY);
  const listed = await mobileModelsWithKeys(f.env, ios);
  assert.deepEqual(listed.map(model => model.keyAvailable), [true, false]);
  assert.ok(!JSON.stringify(listed).includes('keyAvailable'));
  // Every other catalog entry is written back untouched.
  const stored = f.doc();
  assert.deepEqual(stored.models, DOC.models);
  assert.deepEqual(stored.channels[0], DOC.channels[0]);
  assert.equal(stored.revision, undefined);
});

test('responses, stored document and audit never hold plaintext; rollback is audited', async t => {
  const f = fixture(t);
  const texts = [];
  for (const response of [await rotate(f, NEW_KEY), await rotate(f, THIRD), await rollback(f), await f.call('official-models', 'GET')]) { assert.equal(response.status, 200); texts.push(await response.text()); }
  for (const text of texts) for (const secret of [ENV_KEY, NEW_KEY, THIRD, 'keyCipher', 'cipher', 'secretRef', '"previousKey"']) assert.ok(!text.includes(secret), secret);
  for (const secret of [NEW_KEY, THIRD]) assert.ok(!JSON.stringify(f.doc()).includes(secret));
  const audit = f.sqlite.prepare('SELECT action, detail FROM official_catalog_audit ORDER BY revision').all();
  assert.deepEqual(audit.map(row => row.action), ['channels:patch', 'channels:patch', 'channels:rollback-key']);
  for (const secret of [ENV_KEY, NEW_KEY, THIRD, 'cipher']) assert.ok(!JSON.stringify(audit).includes(secret));
  assert.equal(JSON.parse(audit[2].detail).apiKeyRolledBack, true);
});

test('refusals: no previous key, stale revision, unknown channel, wrong method, fields other than key/name/enabled, bad encryption key', async t => {
  const f = fixture(t);
  assert.equal((await rollback(f)).status, 409);
  assert.equal((await f.call('model-channels/deepseek_api_key', 'PATCH', { url: 'https://evil.example.com/v1' })).status, 422);
  assert.equal((await f.call('model-channels/missing', 'PATCH', { apiKey: 'x' })).status, 404);
  assert.equal((await f.call('model-channels/deepseek_api_key/rollback-key', 'PATCH')).status, 405);
  assert.equal((await handleAdminKeyRotation(new Request('https://api.test/admin/model-channels/deepseek_api_key', { method: 'PATCH', body: JSON.stringify({ revision: 1, apiKey: 'x' }) }), f.env)).status, 409);
  assert.equal((await f.call('model-channels/deepseek_api_key', 'PATCH', { apiKey: 'a\nb' })).status, 422);
  assert.equal((await rotate(f, NEW_KEY)).status, 200);
  const broken = { ...f.env, MODEL_CATALOG_ENCRYPTION_KEY: randomBytes(32).toString('base64') };
  await assert.rejects(() => officialSecret(broken, 'DEEPSEEK_API_KEY'), /密钥/);
  assert.equal(await officialSecret({ ...f.env, DB: { prepare() { throw Error('down'); } } }, 'DEEPSEEK_API_KEY'), ENV_KEY);
  assert.ok(isAdminKeyRotationPath('/admin/official-models', 'GET'));
  assert.ok(!isAdminKeyRotationPath('/admin/official-models', 'POST'));
  assert.ok(!isAdminKeyRotationPath('/admin/model-channels', 'POST'));
  assert.ok(isAdminKeyRotationPath('/admin/model-channels/deepseek_api_key/rollback-key', 'POST'));
});

test('patch.mjs wires all three places exactly once and refuses to run twice', t => {
  const dir = mkdtempSync(join(tmpdir(), 'key-rotation-patch-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'index.js');
  writeFileSync(file, [
    'async function handleDeepSeekSpeech(request, env, user) {',
    '  if (!env.DEEPSEEK_API_KEY) return failure2("DeepSeek \\u8BED\\u97F3\\u670D\\u52A1\\u6682\\u672A\\u914D\\u7F6E", 503);',
    '  upstream = await fetch(u, { headers: { authorization: `Bearer ${env.DEEPSEEK_API_KEY}` } });',
    '}',
    'async function handleMobileOfficialModels(request, env, ctx, user) {',
    '  const models = Object.fromEntries((edition === "china" ? china : global).map((model) => [model.id, model]));',
    '  return authJSON2({ models: Object.values(models).filter((model) => env.MOBILE_APP_ATTEST && env[model.secret]).map((model) => model.id) });',
    '}',
    'async function fetch2(p, request, env) {',
    '    if (p.startsWith("/admin/enforcement")) return handleAdminEnforcement(request, env);',
    '}', ''].join('\n'));
  const patch = fileURLToPath(new URL('./patch.mjs', import.meta.url));
  execFileSync(process.execPath, [patch, file]);
  const out = readFileSync(file, 'utf8');
  assert.match(out, /^import \{ handleAdminKeyRotation/);
  assert.ok(!out.includes('env.DEEPSEEK_API_KEY'));
  assert.ok(out.includes('Bearer ${speechKey}'));
  assert.ok(out.includes('await mobileModelsWithKeys(env,'));
  assert.ok(out.includes('model.keyAvailable'));
  assert.ok(out.includes('if (isAdminKeyRotationPath(p, request.method)) return handleAdminKeyRotation(request, env);'));
  execFileSync(process.execPath, ['--check', file]);
  assert.throws(() => execFileSync(process.execPath, [patch, file], { stdio: 'ignore' }));
});
