import { authError, authJSON, authLimit, digest, randomToken, readBoundedJSONBody } from './auth-security.js';

const route = '/auth/desktop-qr/';
const lifetime = 3 * 60 * 1000;
const tokenPattern = /^[a-f0-9]{64}$/;
const providerTables = {apple:'apple_identities',google:'google_identities',github:'github_identities',qq:'qq_identities'};

async function hasProviderAccount(db, provider, userId) {
  if (!provider) return true;
  if (!Object.hasOwn(providerTables, provider)) return false;
  const table = providerTables[provider];
  const exists = await db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?").bind(table).first();
  // Some providers initialize their identity tables only after their first successful login.
  return !!exists && !!await db.prepare('SELECT 1 FROM ' + table + ' WHERE user_id=?').bind(userId).first();
}

export async function ensureDesktopQRSchema(db) {
  await db.batch([
    db.prepare(`CREATE TABLE IF NOT EXISTS desktop_qr_logins (
      poll_hash TEXT PRIMARY KEY,
      scan_hash TEXT NOT NULL UNIQUE,
      display_code TEXT NOT NULL,
      expires_at INTEGER NOT NULL,
      user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
      issued_at INTEGER
    )`),
    db.prepare('CREATE INDEX IF NOT EXISTS desktop_qr_expiry ON desktop_qr_logins(expires_at)'),
  ]);
  try {
    await db.prepare('ALTER TABLE desktop_qr_logins ADD COLUMN provider TEXT').run();
  } catch (error) {
    if (!String(error.message).includes('duplicate column')) throw error;
  }
}

export async function handleDesktopQR(request, env, user, sessionTTL) {
  const action = new URL(request.url).pathname.slice(route.length).replace(/\/+$/, '');
  if (request.method !== 'POST') return authError('method_not_allowed', '请求方式无效。', 405);
  const db = env.DB;
  const now = Date.now();
  let body;
  try { body = await readBoundedJSONBody(request, 1024, {allowEmpty: action === 'start'}); }
  catch { return authError('invalid_qr', '二维码无效。', 400); }

  if (action === 'start') {
    const provider = body.provider ?? null;
    if (provider !== null && (typeof provider !== 'string' || !Object.hasOwn(providerTables, provider))) {
      return authError('invalid_provider', '登录方式无效。', 400);
    }
    const ip = request.headers.get('cf-connecting-ip') || 'local';
    if (!await authLimit(db, 'desktop-qr-start:' + ip, 30, 600000)) {
      return authError('rate_limited', '扫码请求过于频繁。', 429);
    }
    const deviceToken = randomToken();
    const scanToken = randomToken();
    const code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 1000000).padStart(6, '0');
    const expiresAt = now + lifetime;
    await db.batch([
      db.prepare('DELETE FROM desktop_qr_logins WHERE poll_hash IN (SELECT poll_hash FROM desktop_qr_logins WHERE expires_at<=? ORDER BY expires_at LIMIT 64)').bind(now),
      db.prepare('INSERT INTO desktop_qr_logins(poll_hash,scan_hash,display_code,expires_at,provider) VALUES(?,?,?,?,?)')
        .bind(await digest(deviceToken), await digest(scanToken), code, expiresAt, provider),
    ]);
    return authJSON({deviceToken, qr: 'tora://desktop-login/' + scanToken, code, expiresAt});
  }

  if (!['inspect', 'approve', 'poll'].includes(action)) return authError('not_found', '接口不存在。', 404);
  if (action !== 'poll') {
    if (!user) return authError('auth_required', '请先登录 Covey。', 401);
    if (user.banned) return authError('account_banned', '此账号无法登录。', 403);
  }

  const token = action === 'poll' ? body.deviceToken : body.scanToken;
  if (typeof token !== 'string' || !tokenPattern.test(token)) return authError('invalid_qr', '二维码无效。', 400);
  const hash = await digest(token);

  if (action === 'poll') {
    const flow = await db.prepare('SELECT user_id, expires_at FROM desktop_qr_logins WHERE poll_hash=? AND expires_at>?')
      .bind(hash, now).first();
    if (!flow) return authJSON({status:'expired'});
    if (flow.user_id == null) return authJSON({status:'pending'});

    // The same private device token can recover a response lost in transit, but cannot create a second session.
    const session = await digest('tora:desktop-qr-session:' + token);
    await db.batch([
      db.prepare(`INSERT INTO sessions(token,user_id,expires_at)
        SELECT ?, d.user_id, ? FROM desktop_qr_logins d JOIN users u ON u.id=d.user_id
        WHERE d.poll_hash=? AND d.expires_at>? AND d.issued_at IS NULL AND u.banned=0
        ON CONFLICT(token) DO NOTHING`).bind(session, now + sessionTTL, hash, now),
      db.prepare(`UPDATE desktop_qr_logins SET issued_at=? WHERE poll_hash=? AND issued_at IS NULL
        AND EXISTS (SELECT 1 FROM sessions WHERE token=? AND user_id=desktop_qr_logins.user_id)`).bind(now, hash, session),
    ]);
    const issued = await db.prepare(`SELECT 1 FROM desktop_qr_logins d
      JOIN sessions s ON s.user_id=d.user_id JOIN users u ON u.id=s.user_id
      WHERE d.poll_hash=? AND d.expires_at>? AND s.token=? AND s.expires_at>? AND u.banned=0`)
      .bind(hash, now, session, now).first();
    return authJSON(issued ? {status:'approved', token:session} : {status:'expired'});
  }

  const flow = await db.prepare('SELECT display_code, user_id, expires_at, provider FROM desktop_qr_logins WHERE scan_hash=? AND expires_at>?')
    .bind(hash, now).first();
  if (!flow) return authError('qr_expired', '二维码已过期。', 410);
  if (flow.user_id != null && flow.user_id !== user.id) return authError('qr_used', '二维码已使用。', 409);
  const canApprove = await hasProviderAccount(db, flow.provider, user.id);
  if (action === 'inspect') return authJSON({code:flow.display_code, expiresAt:flow.expires_at, provider:flow.provider, canApprove});
  if (!canApprove) return authError('provider_account_required', '请使用所选登录方式登录 Covey 后确认。', 403);
  if (flow.user_id === user.id) return authJSON({ok:true});
  const result = await db.prepare('UPDATE desktop_qr_logins SET user_id=? WHERE scan_hash=? AND user_id IS NULL AND expires_at>?')
    .bind(user.id, hash, now).run();
  return result.meta.changes ? authJSON({ok:true}) : authError('qr_used', '二维码已使用。', 409);
}
