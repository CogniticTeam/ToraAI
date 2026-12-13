import { authError, authJSON, authLimit, digest, randomToken, readAuthBody } from './auth-security.js';
import { gateOfficialRequest } from './enforcement.js';
import { handleToChat } from './tochat.js';
import { channelApiKey, secretChannel } from './official-model-catalog.js';

const modelBase = '/mobile/official-models';
const standardEfforts = ['low', 'medium', 'high', 'xhigh', 'max'];
const definition = (id, name, { deepSeek = false, efforts = standardEfforts } = {}) => {
  const secret = deepSeek ? 'DEEPSEEK_API_KEY' : 'TORA_IOS_OPENAI_API_KEY';
  return {
    id, name, upstreamModel: id, secret, efforts, minimumPlan: null,
    enabled: true, modes: ['chat'], maxOutput: 8192, context: 1_000_000,
    provider: deepSeek ? 'deepseek' : 'openai', inputModalities: deepSeek ? ['text'] : ['text', 'image'],
    url: deepSeek ? 'https://api.deepseek.com/v1/chat/completions' : 'https://api.openai.com/v1/responses',
    protocol: deepSeek ? 'chat' : 'responses', adapter: 'openai', channel: { enabled: true, secretRef: secret },
  };
};
const deepSeekPro = definition('deepseek-v4-pro', 'DeepSeek V4 Pro', { deepSeek: true, efforts: ['high', 'max'] });
const china = [];
const global = [
  deepSeekPro,
  definition('gpt-6.1-sol', 'GPT-6.1 Sol'),
  definition('gpt-6.2-sol', 'GPT-6.2 Sol'), definition('gpt-6.2-astra', 'GPT-6.2 Astra'),
  definition('gpt-6.1-terra', 'GPT-6.1 Terra', { efforts: ['none', ...standardEfforts] }),
  definition('gpt-6-luna', 'GPT-6 Luna'),
];
// Keys follow the /admin channel that owns each secret (DeepSeek channel, or a channel with id
// tora_ios_openai_api_key), so rotating it there applies to iOS too; the env variable is the fallback.
async function withRotatedKeys(env, list) {
  const owners = new Map();
  for (const secret of new Set(list.map(model => model.secret))) owners.set(secret, await secretChannel(env, secret));
  return list.map(model => {
    const owner = owners.get(model.secret);
    return { ...model, channel: owner ? { ...owner, enabled: true, deleted: undefined } : model.channel };
  });
}
async function keyAvailable(env, model) {
  try { if (await channelApiKey(env, model.channel)) return true; } catch { return false; }
  return !!env[model.secret];
}
const opaque = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);

export async function ensureMobileModelAccess(db) {
  await db.batch([
    db.prepare(`CREATE TABLE IF NOT EXISTS mobile_model_challenges (
      challenge TEXT PRIMARY KEY, session_hash TEXT NOT NULL, edition TEXT NOT NULL, expires_at INTEGER NOT NULL
    )`),
    db.prepare('CREATE INDEX IF NOT EXISTS mobile_model_challenge_expiry ON mobile_model_challenges(expires_at)'),
    db.prepare(`CREATE TABLE IF NOT EXISTS mobile_model_grants (
      session_hash TEXT PRIMARY KEY, grant_hash TEXT NOT NULL, edition TEXT NOT NULL, expires_at INTEGER NOT NULL
    )`),
    db.prepare('CREATE INDEX IF NOT EXISTS mobile_model_grant_expiry ON mobile_model_grants(expires_at)'),
  ]);
}

export async function mobileEdition(request, env) {
  const header = request.headers.get('x-tora-china-model-relay');
  if (!header) return env.TORA_EDITION === 'china' ? null : 'global';
  if (opaque(header) && opaque(env.MOBILE_CHINA_RELAY_KEY) && await digest(header) === await digest(env.MOBILE_CHINA_RELAY_KEY)) return 'china';
  return null;
}

export async function overseasEnrollmentAllowed(request, env) {
  if (!env.IP_COUNTRY) return false;
  const ip = request.headers.get('x-forwarded-for')?.split(',').at(-1)?.trim() || '';
  try {
    const response = await env.IP_COUNTRY.fetch('https://geo.internal/?' + new URLSearchParams({ ip }));
    const { country } = response.ok ? await response.json() : {};
    return typeof country === 'string' && /^[A-Z]{2}$/.test(country) && !['CN', 'XX', 'ZZ'].includes(country);
  } catch { return false; }
}

export async function handleMobileOfficialModels(request, env, ctx, user) {
  if (!user) return authError('session_expired', '请先登录', 401);
  if (user.banned) return authError('account_unavailable', '此账号目前不可用。', 403);
  const edition = await mobileEdition(request, env);
  if (!edition) return authError('mobile_region_unavailable', '此版本无法访问官方模型。', 403);
  const listed = edition === 'china' ? china : global;
  const path = new URL(request.url).pathname;
  const needsKeys = (path === modelBase && request.method === 'GET') || path === modelBase + '/chat/completions';
  const models = Object.fromEntries((needsKeys ? await withRotatedKeys(env, listed) : listed).map(model => [model.id, model]));
  if (path === modelBase && request.method === 'GET') {
    const available = [];
    for (const model of Object.values(models)) if (env.MOBILE_APP_ATTEST && await keyAvailable(env, model)) available.push(model);
    return authJSON({ models: available.map(model => ({
      id: model.id, name: model.name, efforts: model.efforts, input_modalities: model.inputModalities,
      allowed: true, enabled: true, modes: model.modes,
    })) });
  }
  if (request.method !== 'POST') return authError('method_not_allowed', '不支持此请求。', 405);
  if (!env.MOBILE_APP_ATTEST) return authError('mobile_attestation_unavailable', 'App 模型认证暂不可用。', 503);
  const sessionHash = await digest(request.headers.get('authorization').slice(7).trim());
  const now = Date.now();

  if (path === modelBase + '/challenge') {
    if (!await authLimit(env.DB, 'mobile-app-attest:' + user.id, 12)) return authError('auth_rate_limited', '请求过于频繁，请稍后重试。', 429);
    if (edition === 'global' && !await overseasEnrollmentAllowed(request, env)) return authError('mobile_region_unavailable', '当前网络无法启用这些官方模型。', 403);
    const challenge = randomToken();
    await env.DB.batch([
      env.DB.prepare('DELETE FROM mobile_model_challenges WHERE expires_at <= ?').bind(now),
      env.DB.prepare('DELETE FROM mobile_model_grants WHERE expires_at <= ?').bind(now),
      env.DB.prepare('INSERT INTO mobile_model_challenges VALUES (?, ?, ?, ?)').bind(challenge, sessionHash, edition, now + 300_000),
    ]);
    return authJSON({ challenge });
  }

  if (path === modelBase + '/attest') {
    const { keyId, challenge, attestation } = await readAuthBody(request);
    if (!opaque(challenge) || typeof keyId !== 'string' || !/^[A-Za-z0-9+/]{43}=$/.test(keyId) ||
        typeof attestation !== 'string' || attestation.length > 24_000 || !/^[A-Za-z0-9+/]+=*$/.test(attestation)) {
      return authError('invalid_app_attestation', 'App 认证信息无效。', 400);
    }
    const consumed = await env.DB.prepare('DELETE FROM mobile_model_challenges WHERE challenge = ? AND session_hash = ? AND edition = ? AND expires_at > ? RETURNING challenge')
      .bind(challenge, sessionHash, edition, now).first();
    if (!consumed) return authError('invalid_app_attestation', 'App 认证已过期，请重试。', 403);
    const response = await env.MOBILE_APP_ATTEST.fetch('https://app-attest.internal/verify', {
      method: 'POST', body: JSON.stringify({ keyId, challenge, attestation }),
    });
    if (!response.ok) return authError('invalid_app_attestation', '无法验证此 iOS App。', 403);
    const grant = randomToken();
    const expiresAt = Math.min(Number(user.expires_at), now + 30 * 24 * 3600_000);
    await env.DB.prepare('INSERT INTO mobile_model_grants VALUES (?, ?, ?, ?) ON CONFLICT(session_hash) DO UPDATE SET grant_hash=excluded.grant_hash, edition=excluded.edition, expires_at=excluded.expires_at')
      .bind(sessionHash, await digest(grant), edition, expiresAt).run();
    return authJSON({ grant, expiresAt });
  }

  if (path !== modelBase + '/chat/completions') return authError('not_found', 'Not Found', 404);
  const grant = request.headers.get('x-tora-ios-model-grant');
  if (!opaque(grant) || !await env.DB.prepare('SELECT 1 FROM mobile_model_grants WHERE session_hash = ? AND grant_hash = ? AND edition = ? AND expires_at > ?')
    .bind(sessionHash, await digest(grant), edition, now).first()) {
    return authError('mobile_model_grant_required', '请先验证 iOS App。', 403);
  }
  if (request.headers.get('x-tochat-mode') !== 'chat' || request.headers.get('x-tora-feature')) {
    return authError('unsupported_mobile_mode', '此入口仅提供 iOS 聊天模型。', 403);
  }
  const gate = await gateOfficialRequest(request, env, ctx, user);
  if (gate) return gate;
  const url = new URL(request.url);
  url.pathname = '/tochat/v1/chat/completions';
  return handleToChat(new Request(url, request), env, ctx, user, { mobileModels: models });
}
