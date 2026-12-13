// Runs the live release locally (unpatched first, then patched) against a throwaway database and
// checks that /models stores and returns the protocol, and that old rows and old clients still work.
import { spawn } from 'node:child_process';
import { mkdtempSync, writeFileSync, readdirSync, copyFileSync, mkdirSync, cpSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const here = new URL('.', import.meta.url).pathname;
const data = mkdtempSync(join(here, 'data-'));
const bindingsFile = join(data, 'bindings.json');
writeFileSync(bindingsFile, JSON.stringify({ ADMIN_TOKEN: 'x'.repeat(40) }));
const patchedBundle = join(here, 'bundle-patched');
cpSync(join(here, 'release', 'bundle'), patchedBundle, { recursive: true });
copyFileSync(join(here, 'index.patched.js'), join(patchedBundle, 'index.js'));
const port = 8797, base = `http://127.0.0.1:${port}`;
const sleep = ms => new Promise(r => setTimeout(r, ms));

async function start(bundle) {
  const child = spawn(process.execPath, ['serve.mjs'], {
    cwd: join(here, 'release'),
    env: { ...process.env, TORA_EDITION: 'global', TORA_DATA_DIR: data, TORA_BINDINGS_FILE: bindingsFile, TORA_SERVICE_PORT: String(port), TORA_WORKER_BUNDLE: bundle },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let log = '';
  child.stdout.on('data', d => { log += d; }); child.stderr.on('data', d => { log += d; });
  for (let i = 0; i < 120; i++) { if (log.includes('ready at')) break; if (child.exitCode !== null) throw new Error(log); await sleep(250); }
  if (!log.includes('ready at')) throw new Error('not ready: ' + log);
  return { stop: async () => { child.kill('SIGTERM'); await new Promise(r => child.once('exit', r)); }, log: () => log };
}
const dbPath = () => {
  const dir = join(data, 'global', 'database', 'miniflare-D1DatabaseObject');
  return join(dir, readdirSync(dir).find(f => f.endsWith('.sqlite') && f !== 'metadata.sqlite'));
};
const api = (path, init = {}) => fetch(base + path, { ...init, headers: { 'content-type': 'application/json', authorization: 'Bearer test-session-token', ...init.headers } })
  .then(async r => ({ status: r.status, body: await r.json().catch(() => null) }));
const check = (label, ok, detail) => { console.log(`${ok ? 'PASS' : 'FAIL'} ${label}${ok ? '' : ' ' + JSON.stringify(detail)}`); if (!ok) process.exitCode = 1; };

// 1. Old bundle: create the schema, a user, a session and a model the way production has them.
let server = await start(join(here, 'release', 'bundle'));
await fetch(base + '/health');
const db = new DatabaseSync(dbPath());
db.exec(`INSERT INTO users(email,salt,hash,created_at) VALUES('test@example.com','s','h','${new Date().toISOString()}')`);
const userId = db.prepare('SELECT id FROM users WHERE email=?').get('test@example.com').id;
db.prepare('INSERT INTO sessions(token,user_id,expires_at) VALUES(?,?,?)').run('test-session-token', userId, Date.now() + 3600e3);
db.close();
let r = await api('/models', { method: 'POST', body: JSON.stringify({ models: ['old-model'], baseURL: 'https://old.example.test/v1', provider: 'custom', protocol: 'anthropic_messages', apiKey: 'k' }) });
check('old bundle accepts a model', r.status === 200, r);
r = await api('/models');
check('old bundle drops the protocol (the bug)', r.body.models[0].protocol === undefined, r.body);
await server.stop();

// 2. Patched bundle on the same database.
server = await start(patchedBundle);
r = await api('/models');
check('existing row still listed, protocol null', r.status === 200 && r.body.models.length === 1 && r.body.models[0].protocol === null, r);
r = await api('/models', { method: 'POST', body: JSON.stringify({ models: ['claude-x', 'claude-y'], baseURL: 'https://anthropic.example.test/v1', provider: 'custom', protocol: 'anthropic_messages', apiKey: 'k' }) });
check('POST with protocol', r.status === 200 && r.body.added === 2, r);
r = await api('/models');
const byModel = Object.fromEntries(r.body.models.map(m => [m.model, m]));
check('GET returns stored protocol', byModel['claude-x'].protocol === 'anthropic_messages' && byModel['claude-y'].protocol === 'anthropic_messages', r.body);
r = await api(`/models/${byModel['claude-x'].id}`, { method: 'PATCH', body: JSON.stringify({ protocol: 'openai_responses' }) });
check('PATCH protocol', r.status === 200, r);
r = await api(`/models/${byModel['claude-y'].id}`, { method: 'PATCH', body: JSON.stringify({ protocol: 'not-a-protocol', enabled: false }) });
check('PATCH ignores invalid protocol', r.status === 200, r);
r = await api('/models', { method: 'POST', body: JSON.stringify({ models: ['old-model'], baseURL: 'https://old.example.test/v1', provider: 'custom', protocol: 'gemini_generate' }) });
check('re-adding an existing model updates its protocol', r.status === 200 && r.body.updated === 1, r);
r = await api('/models', { method: 'POST', body: JSON.stringify({ models: ['legacy-client'], baseURL: 'https://legacy.example.test/v1', provider: 'custom', apiKey: 'k' }) });
check('old client without protocol still works', r.status === 200 && r.body.added === 1, r);
r = await api('/models');
const after = Object.fromEntries(r.body.models.map(m => [m.model, m]));
check('final protocols', after['claude-x'].protocol === 'openai_responses' && after['claude-y'].protocol === 'anthropic_messages' && after['claude-y'].enabled === false
  && after['old-model'].protocol === 'gemini_generate' && after['legacy-client'].protocol === null, r.body.models.map(m => [m.model, m.protocol, m.enabled]));
await server.stop();

// 3. Restart: the column already exists, nothing breaks.
server = await start(patchedBundle);
r = await api('/models');
check('restart keeps data and protocols', r.status === 200 && r.body.models.find(m => m.model === 'claude-x')?.protocol === 'openai_responses', r);
await server.stop();
