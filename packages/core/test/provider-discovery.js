// 服务商预设与模型列表发现回归测试；全程 mock 上游，不使用真实 API Key。
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const testHome = mkdtempSync(join(tmpdir(), 'tora-provider-discovery-'));
process.env.TORA_HOME = testHome;
const realFetch = globalThis.fetch;

try {
  const { PROVIDER_PRESETS } = await import('../src/provider-presets.js');
  const keys = PROVIDER_PRESETS.map((p) => p.key);
  assert.equal(new Set(keys).size, keys.length, '预设 key 不能重复');
  // 已移除或已停服：枢流云 / APIYI（移除）、GitHub Models（2026-07-30 下线）、零一万物（2026-09 停止 API）、Perplexity（Chat Completions 停止支持）
  for (const gone of ['shuliuyun', 'apiyi', 'github', 'lingyiwanwu', 'perplexity']) assert.ok(!keys.includes(gone), gone);
  for (const p of PROVIDER_PRESETS) {
    if (p.key === 'custom') continue;
    assert.match(p.baseURL, p.needKey === false ? /^http:\/\/127\.0\.0\.1:/ : /^https:\/\//, p.key);
    assert.equal(/\{[^}]*\}/.test(p.baseURL), !!p.editableBaseURL, `${p.key} 的占位符必须配合 editableBaseURL`);
  }
  for (const key of ['spark', 'baichuan', 'sensenova', 'fireworks']) {
    assert.equal(PROVIDER_PRESETS.find((p) => p.key === key).modelList, false, `${key} 没有公开的模型列表接口`);
  }

  const { startASAPIServer } = await import('../src/asapi/server.js');
  const server = await startASAPIServer({ port: 0 });
  try {
    const local = `http://127.0.0.1:${server.address().port}`;
    const discover = (body) => realFetch(local + '/admin/models', {
      method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
    });
    let received;

    // Cloudflare：走账户级模型搜索，模型 ID 取 name（id 是 UUID）。
    globalThis.fetch = async (url, init) => {
      received = { url: String(url), init };
      return Response.json({ success: true, errors: [], messages: [], result: [
        { id: '0f002249-7d86-4698-aabf-8529ed86cefb', name: '@cf/meta/llama-3.3-70b-instruct-fp8-fast', task: { name: 'Text Generation' } },
        { id: '1dc9e589-df6b-4e66-ac9f-ceff42d64983', name: '@cf/qwen/qwen3-30b-a3b-fp8', task: { name: 'Text Generation' } },
      ] });
    };
    const cfBase = 'https://api.cloudflare.com/client/v4/accounts/abc123/ai/v1';
    let res = await discover({ provider: 'cloudflare', baseURL: cfBase, apiKey: 'cf-test-token' });
    assert.equal(res.status, 200);
    assert.deepEqual((await res.json()).models, ['@cf/meta/llama-3.3-70b-instruct-fp8-fast', '@cf/qwen/qwen3-30b-a3b-fp8']);
    assert.equal(received.url, 'https://api.cloudflare.com/client/v4/accounts/abc123/ai/models/search?task=Text%20Generation&per_page=500');
    assert.equal(received.init.headers.authorization, 'Bearer cf-test-token');

    // 占位符未替换时不按 Cloudflare 搜索处理（前端会先拦下，这里确认不会拼出搜索地址）。
    received = null;
    globalThis.fetch = async (url) => { received = { url: String(url) }; return new Response('not found', { status: 404 }); };
    res = await discover({ provider: 'cloudflare', baseURL: 'https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1', apiKey: 'x' });
    assert.equal(res.status, 502);
    assert.ok(!received.url.includes('/models/search'));

    // Together：裸数组，只保留对话模型。
    globalThis.fetch = async (url) => {
      received = { url: String(url) };
      return Response.json([
        { id: 'meta-llama/Llama-3.3-70B-Instruct-Turbo', type: 'chat' },
        { id: 'BAAI/bge-large-en-v1.5', type: 'embedding' },
        { id: 'black-forest-labs/FLUX.1-schnell', type: 'image' },
        { id: 'Qwen/Qwen3-235B-A22B', type: 'language' },
      ]);
    };
    res = await discover({ provider: 'together', baseURL: 'https://api.together.ai/v1', apiKey: 'together-test' });
    assert.deepEqual((await res.json()).models, ['meta-llama/Llama-3.3-70B-Instruct-Turbo', 'Qwen/Qwen3-235B-A22B']);
    assert.equal(received.url, 'https://api.together.ai/v1/models');

    // 普通 OpenAI 兼容服务商仍走 {base}/models。
    globalThis.fetch = async (url) => { received = { url: String(url) }; return Response.json({ object: 'list', data: [{ id: 'grok-4.7' }] }); };
    res = await discover({ provider: 'xai', baseURL: 'https://api.x.ai/v1', apiKey: 'xai-test' });
    assert.deepEqual((await res.json()).models, ['grok-4.7']);
    assert.equal(received.url, 'https://api.x.ai/v1/models');
  } finally {
    globalThis.fetch = realFetch;
    await new Promise((resolve) => server.close(resolve));
  }
  console.log('Provider presets, Cloudflare model search, Together chat filter and generic discovery verified.');
} finally {
  globalThis.fetch = realFetch;
  rmSync(testHome, { recursive: true, force: true });
}
