import { authError, authLimit, digest } from './auth-security.js';
import { mobileEdition, overseasEnrollmentAllowed } from './mobile-official-models.js';

const instructions = 'You are Covey, a conversational voice assistant. Speak naturally, keep answers concise, and use the language spoken by the user.';
const outputRate = 24_000;

function openAIProvider(env) {
  const key = env.OPENAI_REALTIME_API_KEY || env.TORA_IOS_OPENAI_API_KEY || env.OPENAI_API_KEY;
  if (!key) return null;
  return {
    endpoint: 'https://api.openai.com/v1/live/sessions',
    headers: { Authorization: 'Bearer ' + key },
    inputRate: outputRate,
    start: {
      type: 'session.start',
      session: {
        model: 'gpt-live-1.1',
        instructions,
        audio: { format: { type: 'audio/pcm', rate: outputRate }, output: { voice: 'marin' } },
        delegation: {
          type: 'responses',
          responses: { model: 'gpt-5.6-luna', tools: [{ type: 'web_search' }], tool_choice: 'auto' },
        },
      },
    },
    ready: 'session.started',
    audioIn: 'session.input_audio.append',
    audioOut: 'session.output_audio.delta',
    userSpeech: 'session.input_transcript.delta',
    mute: 'session.input_audio.mute',
    unmute: 'session.input_audio.unmute',
  };
}

function doubaoProvider(env) {
  const headers = { 'X-Api-Request-Id': crypto.randomUUID(), 'X-Api-Resource-Id': 'volc.speech.dialog' };
  if (env.DOUBAO_REALTIME_API_KEY) {
    headers['X-Api-Key'] = env.DOUBAO_REALTIME_API_KEY;
  } else {
    const appID = env.DOUBAO_REALTIME_APP_ID?.trim();
    const token = env.DOUBAO_REALTIME_ACCESS_TOKEN?.trim();
    if (!/^\d+$/.test(appID ?? '') || !token) return null;
    headers['X-Api-App-Id'] = appID;
    headers['X-Api-Access-Key'] = token;
    // This product constant is specified by Volcengine's legacy authentication guide.
    headers['X-Api-App-Key'] = 'PlgvMymc7f3tQnJ6';
  }
  const inputRate = 16_000;
  return {
    endpoint: 'https://openspeech.bytedance.com/api/v3/duplex/realtime/dialogue',
    headers,
    inputRate,
    start: {
      type: 'session.create',
      session: {
        model: '1.2.6.1',
        instructions,
        audio: {
          input: { format: { type: 'pcm', rate: inputRate } },
          output: { format: { type: 'pcm_s16le', rate: outputRate }, voice: 'zh_female_vv_jupiter_bigtts' },
        },
      },
    },
    ready: 'session.created',
    audioIn: 'input_audio_buffer.append',
    audioOut: 'response.output_audio.delta',
    userSpeech: 'conversation.item.input_audio_transcription.started',
    mute: 'input_audio_mute.commit',
    unmute: 'input_audio_unmute.commit',
  };
}

export async function handleMobileLiveVoice(request, env, user) {
  if (request.method !== 'GET') return authError('method_not_allowed', '不支持此请求。', 405);
  if (!user) return authError('session_expired', '请先登录', 401);
  if (user.banned) return authError('account_unavailable', '此账号目前不可用。', 403);
  if (request.headers.get('upgrade')?.toLowerCase() !== 'websocket') {
    return authError('websocket_required', '实时语音需要 WebSocket 连接。', 426);
  }
  const name = new URL(request.url).searchParams.get('provider');
  if (name !== 'openai' && name !== 'doubao') return authError('invalid_provider', '未知的实时语音服务。', 400);

  const isChinaOrigin = env.TORA_EDITION === 'china' && !request.headers.has('x-tora-china-model-relay');
  const edition = isChinaOrigin ? 'china' : await mobileEdition(request, env);
  if (!edition || (name === 'openai' && (edition !== 'global' || !await overseasEnrollmentAllowed(request, env)))) {
    return authError('mobile_region_unavailable', '此版本无法使用该实时语音服务。', 403);
  }
  const provider = name === 'openai' ? openAIProvider(env) : doubaoProvider(env);
  if (!provider) return authError('voice_unavailable', '实时语音服务暂不可用。', 503);
  if (!await authLimit(env.DB, 'mobile-live-voice:' + user.id, 20, 60_000)) {
    return authError('auth_rate_limited', '请求过于频繁，请稍后重试。', 429);
  }
  if (name === 'openai') provider.headers['OpenAI-Safety-Identifier'] = await digest('tora-live:' + user.id);

  const timeout = new AbortController();
  const timeoutID = setTimeout(() => timeout.abort(), 12_000);
  let upstream;
  try {
    const response = await fetch(provider.endpoint, {
      headers: { ...provider.headers, Upgrade: 'websocket' },
      redirect: 'manual',
      signal: timeout.signal,
    });
    upstream = response.webSocket;
    if (!upstream && response.body) await response.body.cancel();
  } catch {
    return authError('upstream_unavailable', '无法连接实时语音服务。', 502);
  } finally {
    clearTimeout(timeoutID);
  }
  if (!upstream) return authError('upstream_unavailable', '无法连接实时语音服务。', 502);

  const [client, relay] = Object.values(new WebSocketPair());
  bridgeVoice(relay, upstream, provider, Number(user.expires_at));
  return new Response(null, { status: 101, webSocket: client });
}

function bridgeVoice(relay, upstream, provider, expiresAt) {
  let ready = false;
  let closing = false;
  let closed = false;
  let muted = false;
  let inputBudget = provider.inputRate;
  let lastRefill = Date.now();
  let closeTimer;
  const send = (socket, event) => {
    if (socket.readyState === 1) socket.send(JSON.stringify(event));
  };
  function finish(code = 1000) {
    if (closed) return;
    closed = true;
    clearTimeout(startTimer);
    clearTimeout(expiryTimer);
    clearTimeout(closeTimer);
    if (relay.readyState === 1 || relay.readyState === 2) relay.close(code);
    if (upstream.readyState === 1 || upstream.readyState === 2) upstream.close(1000);
  }
  function fail() {
    send(relay, { type: 'error', code: 'upstream_unavailable' });
    finish(1011);
  }
  function endSession() {
    if (closing || closed) return;
    closing = true;
    send(upstream, { type: 'session.close' });
    closeTimer = setTimeout(finish, 4000);
  }
  const startTimer = setTimeout(fail, 12_000);
  const expiryTimer = setTimeout(endSession, Math.max(0, Math.min(expiresAt - Date.now(), 2_147_483_647)));

  relay.accept();
  upstream.accept();
  relay.addEventListener('message', ({ data }) => {
    const event = parseMessage(data, 8192);
    if (event?.type === 'close') { endSession(); return; }
    if (!ready || closing || closed) return;
    if (event?.type === 'mute' || event?.type === 'unmute') {
      const requestedMute = event.type === 'mute';
      if (requestedMute !== muted) {
        muted = requestedMute;
        send(upstream, { type: muted ? provider.mute : provider.unmute });
      }
      return;
    }
    if (muted || event?.type !== 'audio' || !isPCM(event.audio)) return;
    const now = Date.now();
    const bytes = pcmByteLength(event.audio);
    inputBudget = Math.min(provider.inputRate, inputBudget + (now - lastRefill) * provider.inputRate * 2.2 / 1000);
    lastRefill = now;
    if (bytes > inputBudget) return;
    inputBudget -= bytes;
    send(upstream, { type: provider.audioIn, audio: event.audio });
  });
  upstream.addEventListener('message', ({ data }) => {
    const event = parseMessage(data, 524288);
    if (event?.type === 'session.closed') {
      send(relay, { type: 'closed' });
      finish();
    } else if (event?.type === 'error') {
      fail();
    } else if (event?.type === provider.ready && !ready && !closing) {
      ready = true;
      clearTimeout(startTimer);
      send(relay, { type: 'ready', inputRate: provider.inputRate, outputRate });
    } else if (ready && !closing && event?.type === provider.audioOut) {
      const audio = event.delta ?? event.audio;
      if (isPCM(audio)) send(relay, { type: 'audio', audio });
    } else if (ready && !closing && event?.type === provider.userSpeech) {
      send(relay, { type: 'input_speech' });
    }
  });
  relay.addEventListener('close', endSession);
  relay.addEventListener('error', endSession);
  upstream.addEventListener('close', () => {
    if (!closed && !closing) fail();
    else finish();
  });
  upstream.addEventListener('error', fail);
  send(upstream, provider.start);
}

function parseMessage(data, maximumLength) {
  if (typeof data !== 'string' || data.length > maximumLength) return null;
  try { return JSON.parse(data); } catch { return null; }
}

function pcmByteLength(base64) {
  return base64.length / 4 * 3 - (base64.endsWith('==') ? 2 : Number(base64.endsWith('=')));
}

function isPCM(data) {
  return typeof data === 'string' && data.length >= 4 && data.length % 4 === 0 &&
    /^[A-Za-z0-9+/]+={0,2}$/.test(data) && pcmByteLength(data) % 2 === 0;
}
