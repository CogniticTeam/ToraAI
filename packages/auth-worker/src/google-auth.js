import { authJSON, authError, authLimit, digest, randomToken, readAuthBody } from './auth-security.js';
import { verifiedProviderEmail } from './auth-registration.js';
import { ensureFederatedAuth, signInOrBeginRegistration } from './federated-auth.js';
import { identityTokenVerifier } from './provider-id-token.js';

const defaultAudience = '317703780625-ff2m44u3kt6g02k65ngonlpe9afs1atv.apps.googleusercontent.com';
const challengeTTL = 5 * 60 * 1000;
const verifyGoogleIdentityToken = identityTokenVerifier({
  keysURL: 'https://www.googleapis.com/oauth2/v3/certs',
  issuers: ['https://accounts.google.com', 'accounts.google.com'],
  defaultAudience,
});
const invalidAuthorization = () => authError('google_authorization_invalid', 'Google 授权未完成，请重试。', 401);

export async function handleGoogleAuth(request, env, createSession) {
  const path = new URL(request.url).pathname;
  if (path !== '/auth/google/challenge' && path !== '/auth/google/login') return authError('not_found', '接口不存在', 404);
  if (request.method !== 'POST') return authError('method_not_allowed', '请求方法无效', 405);
  const db = env.DB;
  if (!await authLimit(db, `google-ip:${request.headers.get('cf-connecting-ip') || 'local'}`, 40)) {
    return authError('auth_rate_limited', '操作过于频繁，请稍后重试', 429);
  }
  await ensureFederatedAuth(db);

  if (path === '/auth/google/challenge') {
    const id = randomToken();
    const nonce = randomToken();
    const now = Date.now();
    await db.prepare('DELETE FROM google_auth_challenges WHERE id IN (SELECT id FROM google_auth_challenges WHERE expires_at<=? ORDER BY expires_at LIMIT 128)')
      .bind(now).run();
    await db.prepare('INSERT INTO google_auth_challenges(id,nonce_hash,created_at,expires_at) VALUES(?,?,?,?)')
      .bind(id, await digest(nonce), now, now + challengeTTL).run();
    return authJSON({ id, nonce, expires_at: now + challengeTTL });
  }

  const body = await readAuthBody(request);
  if (typeof body.challenge_id !== 'string' || !/^[a-f0-9]{64}$/.test(body.challenge_id)) return invalidAuthorization();
  const challenge = await db.prepare('SELECT * FROM google_auth_challenges WHERE id=? AND expires_at>?')
    .bind(body.challenge_id, Date.now()).first();
  if (!challenge) return invalidAuthorization();

  let claims;
  try {
    const audience = env.GOOGLE_IOS_CLIENT_ID || defaultAudience;
    claims = await verifyGoogleIdentityToken(body.identity_token, {
      audience, nonceHash: challenge.nonce_hash, createdAt: challenge.created_at, fetcher: env.GOOGLE_AUTH_HTTP || fetch,
    });
    if (claims.azp !== undefined && claims.azp !== audience) return invalidAuthorization();
  } catch (error) {
    return error.message === 'provider_unavailable'
      ? authError('google_unavailable', 'Google 登录暂不可用，请稍后重试。', 503)
      : invalidAuthorization();
  }
  const consumed = await db.prepare('DELETE FROM google_auth_challenges WHERE id=? AND expires_at>? RETURNING id')
    .bind(challenge.id, Date.now()).first();
  if (!consumed) return invalidAuthorization();
  return signInOrBeginRegistration(db, { provider: 'google', subject: claims.sub, email: verifiedProviderEmail(claims) }, createSession);
}
