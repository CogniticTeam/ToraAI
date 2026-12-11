import { authError, authLimit, readAuthBody } from './auth-security.js';
import { ensureFederatedAuth, sendQQRegistrationCode, signInOrBeginRegistration } from './federated-auth.js';
import { fetchProvider } from './provider-id-token.js';

const defaultAppID = '1906477145';
const invalidAuthorization = () => authError('qq_authorization_invalid', 'QQ 授权未完成，请重试。', 401);
const unavailable = () => authError('qq_unavailable', 'QQ 登录暂不可用，请稍后重试。', 503);
const validAccessToken = token =>
  typeof token === 'string' && token.length > 0 && token.length <= 2048 && !/[\s\x00-\x1F\x7F]/u.test(token);

export async function handleQQAuth(request, env, createSession) {
  const path = new URL(request.url).pathname;
  if (path !== '/auth/qq/login' && path !== '/auth/qq/email-code') {
    return authError('not_found', '接口不存在', 404);
  }
  if (request.method !== 'POST') return authError('method_not_allowed', '请求方法无效', 405);
  if (path === '/auth/qq/email-code') return sendQQRegistrationCode(request, env);

  const body = await readAuthBody(request);
  if (!validAccessToken(body.access_token)) return invalidAuthorization();
  if (!await authLimit(env.DB, `qq-login-ip:${request.headers.get('cf-connecting-ip') || 'local'}`, 40)) {
    return authError('auth_rate_limited', '操作过于频繁，请稍后重试', 429);
  }
  const { subject, error } = await verifyAccessToken(env, body.access_token);
  if (error) return error;
  await ensureFederatedAuth(env.DB);
  return signInOrBeginRegistration(env.DB, {
    provider: 'qq',
    subject,
    legacyQQClient: body.supports_optional_email !== 'true' && body.supports_optional_email !== true,
  }, createSession);
}

export async function verifyQQDeletion(env, user, token) {
  const invalidProof = () => authError('qq_deletion_proof_required', '请使用已关联的 QQ 账号确认注销。', 401);
  if (!validAccessToken(token)) return invalidProof();
  const linked = await env.DB.prepare('SELECT subject FROM qq_identities WHERE user_id=?').bind(user.id).first();
  if (!linked) return invalidProof();
  const { subject, error } = await verifyAccessToken(env, token);
  return error ?? (subject === linked.subject ? null : invalidProof());
}

async function verifyAccessToken(env, token) {
  const endpoint = new URL('https://graph.qq.com/oauth2.0/me');
  endpoint.search = new URLSearchParams({ access_token: token, fmt: 'json' });
  let identity;
  try {
    const response = await fetchProvider(env.QQ_AUTH_HTTP || fetch, endpoint.href, {
      signal: AbortSignal.timeout(8000),
      redirect: 'manual',
    });
    if ([400, 401, 403].includes(response.status)) return { error: invalidAuthorization() };
    if (!response.ok) return { error: unavailable() };
    const raw = await response.text();
    if (raw.length > 16384) return { error: unavailable() };
    const jsonp = /^\s*callback\s*\(\s*(\{[\s\S]*\})\s*\)\s*;?\s*$/.exec(raw);
    identity = JSON.parse(jsonp ? jsonp[1] : raw);
  } catch {
    return { error: unavailable() };
  }

  if (identity?.error || String(identity?.client_id) !== (env.QQ_IOS_APP_ID || defaultAppID) ||
      typeof identity?.openid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(identity.openid)) {
    return { error: invalidAuthorization() };
  }
  return { subject: identity.openid };
}
