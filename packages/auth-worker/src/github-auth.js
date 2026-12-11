import { authJSON, authError, authLimit, digest, randomToken, readAuthBody } from './auth-security.js';
import { isValidEmail } from './auth-registration.js';
import { ensureFederatedAuth, signInOrBeginRegistration } from './federated-auth.js';
import { fetchProvider } from './provider-id-token.js';

const callbackURI = 'https://api.cogniticteam.com/auth/github/callback';
const authorizationURI = 'https://github.com/login/oauth/authorize';
const exchangeURI = 'https://github.com/login/oauth/access_token';
const appCallback = 'cognitic-tora://auth/github';
const defaultClientID = 'Ov23liyHK0cQGPcKBqmO';
const flowTTL = 10 * 60 * 1000;
const flowKey = /^[a-f0-9]{64}$/;
const oauthCode = /^[A-Za-z0-9_-]{1,1024}$/;
const invalidAuthorization = () => authError('github_authorization_invalid', 'GitHub 授权未完成，请重试。', 401);

function callbackResponse(url) {
  const params = url.searchParams;
  const state = params.get('state');
  const code = params.get('code');
  const errors = params.getAll('error');
  const codes = params.getAll('code');
  const validState = params.getAll('state').length === 1 && flowKey.test(state ?? '');
  const validCode = codes.length === 1 && errors.length === 0 && oauthCode.test(code ?? '');
  const cancelled = codes.length === 0 && errors.length === 1 && errors[0] === 'access_denied';
  if (!validState || (!validCode && !cancelled)) {
    return authError('github_callback_invalid', 'GitHub 回调参数无效，请从 Covey 重新发起登录。', 400);
  }
  // The initiating iOS app completes the exchange against its own regional service.
  // Only that app has the handoff token, which never passes through the browser.
  const redirect = new URL(appCallback);
  redirect.searchParams.set('state', state);
  if (cancelled) redirect.searchParams.set('error', 'access_denied');
  else redirect.searchParams.set('code', code);
  return new Response(null, {
    status: 302,
    headers: { location: redirect.href, 'cache-control': 'no-store', 'referrer-policy': 'no-referrer' },
  });
}

async function startAuthorization(db, clientID) {
  const state = randomToken();
  const handoff = randomToken();
  const verifier = randomToken();
  const hashedVerifier = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)));
  const challenge = btoa(String.fromCharCode(...hashedVerifier)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
  const now = Date.now();
  await db.prepare('DELETE FROM github_auth_flows WHERE state_hash IN (SELECT state_hash FROM github_auth_flows WHERE expires_at<=? ORDER BY expires_at LIMIT 128)')
    .bind(now).run();
  await db.prepare('INSERT INTO github_auth_flows(state_hash,handoff_hash,code_verifier,expires_at) VALUES(?,?,?,?)')
    .bind(await digest(state), await digest(handoff), verifier, now + flowTTL).run();
  const authorizationURL = new URL(authorizationURI);
  authorizationURL.search = new URLSearchParams({
    client_id: clientID, redirect_uri: callbackURI, response_type: 'code', scope: 'user:email',
    state, code_challenge: challenge, code_challenge_method: 'S256',
  });
  return authJSON({ authorization_url: authorizationURL.href, state, handoff_token: handoff });
}

async function githubJSON(fetcher, url, options) {
  let response;
  try {
    response = await fetchProvider(fetcher, url, { ...options, redirect: 'manual', signal: AbortSignal.timeout(8000) });
  } catch {
    throw new Error('upstream_unavailable');
  }
  if (response.status === 401) throw new Error('invalid_authorization');
  if (!response.ok) throw new Error('upstream_unavailable');
  try {
    return await response.json();
  } catch {
    throw new Error('upstream_unavailable');
  }
}

async function exchangeAuthorization(env, clientID, flow, code, createSession) {
  const fetcher = env.GITHUB_AUTH_HTTP || fetch;
  const unavailable = () => authError('github_unavailable', 'GitHub 登录暂不可用，请稍后重试。', 503);
  try {
    const response = await githubJSON(fetcher, exchangeURI, {
      method: 'POST',
      headers: { accept: 'application/json', 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        client_id: clientID, client_secret: env.GITHUB_CLIENT_SECRET, redirect_uri: callbackURI,
        code, code_verifier: flow.code_verifier,
      }),
    });
    if (response?.error === 'incorrect_client_credentials') return unavailable();
    const token = response?.access_token;
    if (response?.error || typeof token !== 'string' || !/^[A-Za-z0-9_-]{1,1024}$/.test(token)) {
      return invalidAuthorization();
    }
    const githubAPIOptions = {
      headers: {
        authorization: 'Bearer ' + token, accept: 'application/vnd.github+json',
        'user-agent': 'Covey', 'x-github-api-version': '2026-03-10',
      },
    };
    const account = await githubJSON(fetcher, 'https://api.github.com/user', githubAPIOptions);
    if (!Number.isSafeInteger(account?.id) || account.id <= 0) return invalidAuthorization();
    const identity = {
      provider: 'github', subject: String(account.id),
      readEmail: async () => {
        const emails = await githubJSON(fetcher, 'https://api.github.com/user/emails?per_page=100', githubAPIOptions);
        if (!Array.isArray(emails)) throw new Error('upstream_unavailable');
        const verified = emails.filter(entry => entry?.verified === true && isValidEmail(entry.email));
        return (verified.find(entry => entry.primary === true) ?? verified[0])?.email.toLowerCase();
      },
    };
    return await signInOrBeginRegistration(env.DB, identity, createSession);
  } catch (error) {
    if (error.message === 'upstream_unavailable') return unavailable();
    if (error.message === 'invalid_authorization') return invalidAuthorization();
    throw error;
  }
}

export async function handleGitHubAuth(request, env, createSession) {
  const url = new URL(request.url);
  const path = url.pathname;
  const methodNotAllowed = () => authError('method_not_allowed', '请求方法无效', 405);
  if (path === '/auth/github/callback') return request.method === 'GET' ? callbackResponse(url) : methodNotAllowed();
  if (path !== '/auth/github/start' && path !== '/auth/github/login') return authError('not_found', '接口不存在', 404);
  if (request.method !== 'POST') return methodNotAllowed();
  if (!env.GITHUB_CLIENT_SECRET) {
    return authError('github_not_configured', 'GitHub 登录暂未配置。', 503);
  }
  const clientID = env.GITHUB_CLIENT_ID || defaultClientID;
  const db = env.DB;
  const ip = request.headers.get('cf-connecting-ip') || 'local';
  if (!await authLimit(db, 'github-ip:' + ip, 40)) {
    return authError('auth_rate_limited', '操作过于频繁，请稍后重试', 429);
  }
  await ensureFederatedAuth(db);
  if (path === '/auth/github/start') return startAuthorization(db, clientID);

  const { state, code, handoff_token: handoff } = await readAuthBody(request);
  if (typeof state !== 'string' || !flowKey.test(state) || typeof handoff !== 'string' || !flowKey.test(handoff) ||
      typeof code !== 'string' || !oauthCode.test(code)) return invalidAuthorization();
  const flow = await db.prepare('DELETE FROM github_auth_flows WHERE state_hash=? AND handoff_hash=? AND expires_at>? RETURNING code_verifier')
    .bind(await digest(state), await digest(handoff), Date.now()).first();
  if (!flow) return invalidAuthorization();
  return exchangeAuthorization(env, clientID, flow, code, createSession);
}
