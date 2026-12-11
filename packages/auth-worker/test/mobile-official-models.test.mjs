import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { ensureMobileModelAccess, handleMobileOfficialModels } from '../src/mobile-official-models.js';
import { handleMobileLiveVoice } from '../src/mobile-live-voice.js';

function fixture(t) {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY); INSERT INTO users VALUES (1); CREATE TABLE auth_flow_limits(id TEXT PRIMARY KEY, window INTEGER, total INTEGER);');
  for (const file of ['0003_subscriptions.sql', '0004_quota_resets.sql','0017_app_store_subscriptions.sql','0019_subscription_promotions.sql', '0008_model_access_trials.sql', '0010_doubao_work.sql']) {
    sqlite.exec(readFileSync(new URL('../migrations/' + file, import.meta.url), 'utf8'));
  }
  const DB = {
    prepare(sql) {
      const bind = (...args) => ({
        run: () => ({ meta: { changes: sqlite.prepare(sql).run(...args).changes } }),
        first: () => sqlite.prepare(sql).get(...args) ?? null,
        all: () => ({ results: sqlite.prepare(sql).all(...args) }),
      });
      return { ...bind(), bind };
    },
    async batch(statements) {
      sqlite.exec('BEGIN');
      try {
        const results = statements.map(statement => statement.run());
        sqlite.exec('COMMIT');
        return results;
      } catch (error) {
        sqlite.exec('ROLLBACK');
        throw error;
      }
    },
  };
  const calls = [];
  const env = {
    DB, ABUSE_ENFORCEMENT_ENABLED: '0', TURNSTILE_DEV_BYPASS: '1',
    DEEPSEEK_API_KEY: 'deepseek-fixture', TORA_IOS_OPENAI_API_KEY: 'openai-fixture',
    MOBILE_CHINA_RELAY_KEY: 'c'.repeat(64),
    MOBILE_APP_ATTEST: { fetch: async () => new Response(null, { status: 204 }) },
    IP_COUNTRY: { fetch: async () => Response.json({ country: 'SG' }) },
  };
  const ctx = { waitUntil(task) { calls.push(task); } };
  const user = { id: 1, expires_at: Date.now() + 60_000 };
  const call = (path = '', { edition, token = 'session-one', body, grant, claimedFeature, account = user } = {}) => {
    const headers = { authorization: 'Bearer ' + token };
    if (edition) headers['x-tora-china-model-relay'] = edition;
    if (grant) headers['x-tora-ios-model-grant'] = grant;
    if (claimedFeature) headers['x-tora-feature'] = claimedFeature;
    if (path === '/chat/completions') Object.assign(headers, {
      'x-tochat-mode': 'chat', 'x-tochat-message-id': crypto.randomUUID(), 'x-tochat-request-id': crypto.randomUUID(),
    });
    return handleMobileOfficialModels(new Request('https://api.fixture.invalid/mobile/official-models' + path, {
      method: body === undefined ? 'GET' : 'POST', headers, body: body === undefined ? undefined : JSON.stringify(body),
    }), env, ctx, account);
  };
  return { DB, call, env, calls };
}

const message = model => ({ model, messages: [{ role: 'user', content: 'fixture' }], max_tokens: 256 });

async function enroll(call, options = {}) {
  const challengeResponse = await call('/challenge', { ...options, body: {} });
  assert.equal(challengeResponse.status, 200);
  const { challenge } = await challengeResponse.json();
  const proof = { challenge, keyId: 'a'.repeat(43) + '=', attestation: 'Zml4dHVyZQ==' };
  const response = await call('/attest', { ...options, body: proof });
  assert.equal(response.status, 200);
  return { grant: (await response.json()).grant, proof };
}

test('mobile catalogs are separate and grants require attested, edition-bound enrollment', async t => {
  const { DB, call, env } = fixture(t);
  await ensureMobileModelAccess(DB);
  const edition = env.MOBILE_CHINA_RELAY_KEY;
  const models = async options => (await (await call('', options)).json()).models.map(row => row.id);
  assert.deepEqual(await models({ edition }), []);
  assert.deepEqual(await models(), ['deepseek-v4-pro', 'gpt-6.1-sol', 'gpt-6.2-sol', 'gpt-6.2-astra', 'gpt-6.1-terra', 'gpt-6-luna']);
  assert.equal((await call('', { edition: 'f'.repeat(64) })).status, 403);
  assert.equal((await call('', { account: null })).status, 401);
  assert.equal((await call('/chat/completions', { body: message('gpt-6.2-sol') })).status, 403);
  const local = await enroll(call, { edition });
  assert.equal((await call('/attest', { edition, body: local.proof })).status, 403);
  assert.equal((await call('/chat/completions', { grant: local.grant, body: message('gpt-6.2-sol') })).status, 403);
  assert.equal((await call('/chat/completions', { edition, grant: local.grant, token: 'session-two', body: message('deepseek-v4-pro') })).status, 403);
  assert.equal((await call('/chat/completions', { edition, grant: local.grant, body: message('gpt-6.2-sol') })).status, 400);
  assert.equal((await call('/chat/completions', { edition, grant: local.grant, body: message('deepseek-v4-pro') })).status, 400);
  env.IP_COUNTRY = { fetch: async () => Response.json({ country: 'CN' }) };
  assert.equal((await call('/challenge', { body: {} })).status, 403);
});

test('allowed iOS requests use pinned upstreams and separate server keys', async t => {
  const { DB, call, env, calls } = fixture(t);
  await ensureMobileModelAccess(DB);
  const outgoing = [];
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    const request = JSON.parse(init.body);
    outgoing.push({ url, key: init.headers.authorization, model: request.model });
    const chunks = url.includes('openai.com') ? [
      { type: 'response.output_text.delta', delta: 'OK' },
      { type: 'response.completed', response: { usage: { input_tokens: 3, output_tokens: 1, total_tokens: 4 } } },
    ] : [{ choices: [{ delta: { content: 'OK' }, finish_reason: 'stop' }], usage: { total_tokens: 4 } }];
    return new Response(chunks.map(chunk => 'data: ' + JSON.stringify(chunk) + '\n\n').join('') + 'data: [DONE]\n\n', {
      headers: { 'content-type': 'text/event-stream' },
    });
  });
  const overseas = await enroll(call, { token: 'session-two' });
  assert.equal((await call('/chat/completions', { token: 'session-two', grant: overseas.grant, claimedFeature: 'tocode', body: message('gpt-6.2-sol') })).status, 403);
  for (const [model, options] of [
    ['deepseek-v4-pro', { token: 'session-two', grant: overseas.grant }],
    ['gpt-6.1-sol', { token: 'session-two', grant: overseas.grant }],
  ]) {
    const response = await call('/chat/completions', { ...options, body: message(model) });
    assert.equal(response.status, 200);
    assert.match(await response.text(), /OK/);
  }
  await Promise.all(calls);
  assert.deepEqual(outgoing, [
    { url: 'https://api.deepseek.com/v1/chat/completions', key: 'Bearer deepseek-fixture', model: 'deepseek-v4-pro' },
    { url: 'https://api.openai.com/v1/responses', key: 'Bearer openai-fixture', model: 'gpt-6.1-sol' },
  ]);
});

test('live voice enforces edition and session policy before connecting upstream', async t => {
  const { env } = fixture(t);
  const user = { id: 1, expires_at: Date.now() + 60_000 };
  const connect = (provider, account = user, relayKey) => handleMobileLiveVoice(
    new Request('https://api.fixture.invalid/mobile/live-voice?provider=' + provider, {
      headers: { Upgrade: 'websocket', ...(relayKey && { 'X-Covey-China-Model-Relay': relayKey }) },
    }), env, account,
  );
  const upstream = t.mock.method(globalThis, 'fetch', () => { throw new Error('Unexpected upstream call'); });
  assert.equal((await connect('openai', null)).status, 401);
  assert.equal((await connect('doubao', { ...user, banned: 1 })).status, 403);
  assert.equal((await connect('openai', user, env.MOBILE_CHINA_RELAY_KEY)).status, 403);
  assert.equal((await connect('doubao', user, 'a'.repeat(64))).status, 403);
  env.IP_COUNTRY = { fetch: async () => Response.json({ country: 'CN' }) };
  assert.equal((await connect('openai')).status, 403);
  env.DOUBAO_REALTIME_APP_ID = 'invalid-id';
  env.DOUBAO_REALTIME_ACCESS_TOKEN = 'token-fixture';
  assert.equal((await connect('doubao', user, env.MOBILE_CHINA_RELAY_KEY)).status, 503);
  assert.equal(upstream.mock.callCount(), 0);
});

test('live voice relays provider-specific PCM, mute and close events in both editions', async t => {
  const { env } = fixture(t);
  const user = { id: 1, expires_at: Date.now() + 60_000 };
  env.DOUBAO_REALTIME_APP_ID = '1234567890';
  env.DOUBAO_REALTIME_ACCESS_TOKEN = 'token-fixture';

  class Socket extends EventTarget {
    readyState = 0;
    sent = [];
    accept() { this.readyState = 1; }
    send(value) { this.sent.push(JSON.parse(value)); }
    close() { this.readyState = 3; }
    receive(event) { this.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(event) })); }
  }
  const NativeResponse = globalThis.Response;
  const nativePair = globalThis.WebSocketPair;
  let relay;
  globalThis.WebSocketPair = class {
    constructor() { return { 0: new Socket(), 1: relay }; }
  };
  globalThis.Response = class extends NativeResponse {
    constructor(body, init) {
      if (init?.status === 101) return { status: 101, webSocket: init.webSocket };
      super(body, init);
    }
  };
  t.after(() => {
    globalThis.Response = NativeResponse;
    if (nativePair) globalThis.WebSocketPair = nativePair;
    else delete globalThis.WebSocketPair;
  });
  let upstream;
  const fetch = t.mock.method(globalThis, 'fetch', async () => ({ webSocket: upstream }));
  const frame = 'AQI=';
  for (const [provider, rate, start, ready, input, output, mute, unmute] of [
    ['openai', 24_000, 'session.start', 'session.started', 'session.input_audio.append', 'session.output_audio.delta', 'session.input_audio.mute', 'session.input_audio.unmute'],
    ['doubao', 16_000, 'session.create', 'session.created', 'input_audio_buffer.append', 'response.output_audio.delta', 'input_audio_mute.commit', 'input_audio_unmute.commit'],
  ]) {
    upstream = new Socket();
    relay = new Socket();
    try {
      const headers = { Upgrade: 'websocket' };
      if (provider === 'doubao') headers['X-Covey-China-Model-Relay'] = env.MOBILE_CHINA_RELAY_KEY;
      const request = new Request('https://api.fixture.invalid/mobile/live-voice?provider=' + provider, { headers });
      assert.equal((await handleMobileLiveVoice(request, env, user)).status, 101);
      assert.equal(upstream.sent[0].type, start);
      const [url, options] = fetch.mock.calls.at(-1).arguments;
      if (provider === 'openai') {
        assert.equal(url, 'https://api.openai.com/v1/live/sessions');
        assert.equal(options.headers.Authorization, 'Bearer openai-fixture');
        assert.equal(upstream.sent[0].session.model, 'gpt-live-1.1');
      } else {
        assert.equal(url, 'https://openspeech.bytedance.com/api/v3/duplex/realtime/dialogue');
        assert.equal(options.headers['X-Api-Access-Key'], 'token-fixture');
      }
      upstream.receive({ type: ready });
      assert.deepEqual(relay.sent[0], { type: 'ready', inputRate: rate, outputRate: 24_000 });
      relay.receive({ type: 'audio', audio: 'AA==' });
      assert.equal(upstream.sent.length, 1);
      relay.receive({ type: 'audio', audio: frame });
      assert.deepEqual(upstream.sent.at(-1), { type: input, audio: frame });
      upstream.receive({ type: output, delta: frame });
      assert.deepEqual(relay.sent.at(-1), { type: 'audio', audio: frame });
      relay.receive({ type: 'mute' });
      relay.receive({ type: 'audio', audio: frame });
      assert.deepEqual(upstream.sent.at(-1), { type: mute });
      relay.receive({ type: 'unmute' });
      assert.deepEqual(upstream.sent.at(-1), { type: unmute });
      if (provider === 'openai') {
        relay.readyState = 2;
        relay.dispatchEvent(new Event('close'));
      } else {
        relay.receive({ type: 'close' });
      }
      assert.deepEqual(upstream.sent.at(-1), { type: 'session.close' });
    } finally {
      upstream.receive({ type: 'session.closed' });
    }
    if (provider === 'doubao') assert.deepEqual(relay.sent.at(-1), { type: 'closed' });
    assert.equal(relay.readyState, 3);
    assert.equal(upstream.readyState, 3);
  }
});
