import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const home = mkdtempSync(join(tmpdir(), 'tora-protocol-persistence-'));
process.env.TORA_HOME = home;
const realFetch = globalThis.fetch;
const { loadConfig, saveConfig } = await import('../src/config.js');
const { resolveRunCfg } = await import('../src/asapi/bridge.js');
const { startASAPIServer } = await import('../src/asapi/server.js');

after(() => {
  globalThis.fetch = realFetch;
  rmSync(home, { recursive: true, force: true });
});

test('协议与端点独立选择，Covey 显式端点优先于兼容环境变量', t => {
  const keys = ['OPENAI_BASE_URL', 'TORA_BASE_URL', 'TORA_PROTOCOL'];
  const saved = keys.map(key => process.env[key]);
  t.after(() => keys.forEach((key, index) => {
    if (saved[index] === undefined) delete process.env[key];
    else process.env[key] = saved[index];
  }));
  process.env.OPENAI_BASE_URL = 'https://generic.fixture.invalid/v1';
  process.env.TORA_BASE_URL = 'http://127.0.0.1:4321/v1';
  delete process.env.TORA_PROTOCOL;
  assert.equal(loadConfig().baseURL, process.env.TORA_BASE_URL);
  delete process.env.TORA_BASE_URL;
  process.env.TORA_PROTOCOL = 'openai_responses';
  assert.equal(loadConfig().baseURL, process.env.OPENAI_BASE_URL);
  assert.equal(loadConfig().protocol, 'openai_responses');
});

test('模型列表和会话恢复保留原生协议及各自凭证', () => {
  saveConfig({ modelList: [
    { id: 'gemini', provider: 'google', protocol: 'gemini_generate', baseURL: 'https://generativelanguage.googleapis.com/v1beta', apiKey: 'google-key', model: 'gemini-2.5-flash', enabled: true },
    { id: 'responses', provider: 'openai', protocol: 'openai_responses', baseURL: 'https://api.openai.com/v1', apiKey: 'openai-key', model: 'gpt-4o-mini', enabled: true }
  ] });
  for (const [model, protocol, apiKey] of [['gemini-2.5-flash', 'gemini_generate', 'google-key'], ['gpt-4o-mini', 'openai_responses', 'openai-key']]) {
    const cfg = resolveRunCfg({ config: { model_source: 'custom', chat_model_config: { credential_id: '', model, parameters: {} } } });
    assert.equal(cfg.protocol, protocol);
    assert.equal(cfg.apiKey, apiKey);
  }
});

test('Desktop 模型配置与原生模型列表通过 ASAPI 保留协议', async () => {
  const server = await startASAPIServer({ port: 0 });
  try {
    const local = `http://127.0.0.1:${server.address().port}`;
    const created = await realFetch(local + '/admin/models-config', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ provider: 'google', label: 'Google Gemini', protocol: 'gemini_generate', model: 'gemini-2.5-flash', baseURL: 'https://generativelanguage.googleapis.com/v1beta', apiKey: 'google-key' })
    });
    assert.equal(created.status, 200);
    assert.equal(loadConfig().modelList.find(model => model.provider === 'google' && model.model === 'gemini-2.5-flash').protocol, 'gemini_generate');
    const listed = await realFetch(local + '/admin/models-config');
    assert.equal((await listed.json()).models.find(model => model.provider === 'google' && model.model === 'gemini-2.5-flash').protocol, 'gemini_generate');

    let upstream;
    globalThis.fetch = async (url, init) => {
      upstream = { url: String(url), headers: init.headers };
      return Response.json({ models: [{ name: 'models/gemini-2.5-flash' }, { name: 'models/gemini-embedding-001' }] });
    };
    const discovered = await realFetch(local + '/admin/models', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ provider: 'google', protocol: 'gemini_generate', baseURL: 'https://generativelanguage.googleapis.com/v1beta', apiKey: 'google-key' })
    });
    assert.equal(discovered.status, 200);
    assert.deepEqual((await discovered.json()).models, ['gemini-2.5-flash']);
    assert.equal(upstream.url, 'https://generativelanguage.googleapis.com/v1beta/models');
    assert.equal(upstream.headers['x-goog-api-key'], 'google-key');
    assert.equal(upstream.headers.authorization, undefined);
  } finally {
    globalThis.fetch = realFetch;
    await new Promise(resolve => server.close(resolve));
  }
});
