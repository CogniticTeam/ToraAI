import schema from '../migrations/0016_federated_auth.sql';
import { authJSON, authError, authLimit, digest, randomToken, readAuthBody, verifyEmailCode } from './auth-security.js';
import { invalidUsername, isValidEmail, registrationUsername, usernameTaken } from './auth-registration.js';
import { sendEmailCode } from './auth-email-flows.js';

const initialized = new WeakMap();
const identityTables = { apple: 'apple_identities', google: 'google_identities', github: 'github_identities', qq: 'qq_identities' };
const verificationErrors = {
  apple: ['apple_email_required', '请允许 Apple 提供邮箱后重试'],
  google: ['google_email_required', '请使用已验证邮箱的 Google 账号'],
  github: ['github_email_required', '请先验证 GitHub 账号的邮箱。'],
};
const registrationTTL = 10 * 60 * 1000;
const qqEmailPurpose = 'qq_signup';
const tokenPattern = /^[a-f0-9]{64}$/;
const qqCodeKey = (tokenHash, email) => `qq-signup:${tokenHash}:${email}`;

async function initializeFederatedAuth(db) {
  await db.exec(schema);
  const table = await db.prepare("SELECT sql FROM sqlite_master WHERE type='table' AND name='federated_signups'").first();
  if (table.sql.includes("'qq'")) return;
  // Existing databases can still have an older provider constraint.
  // Keep their outstanding signup proofs and replace the constraint in one transaction.
  await db.batch([
    db.prepare("CREATE TABLE federated_signups_upgrade (token_hash TEXT PRIMARY KEY, provider TEXT NOT NULL CHECK(provider IN ('apple','google','github','qq')), subject TEXT NOT NULL, email TEXT NOT NULL, expires_at INTEGER NOT NULL)"),
    db.prepare('INSERT INTO federated_signups_upgrade SELECT token_hash,provider,subject,email,expires_at FROM federated_signups'),
    db.prepare('DROP TABLE federated_signups'),
    db.prepare('ALTER TABLE federated_signups_upgrade RENAME TO federated_signups'),
    db.prepare('CREATE INDEX federated_signup_expiry ON federated_signups(expires_at)'),
    db.prepare('CREATE INDEX federated_signup_identity ON federated_signups(provider,subject)'),
  ]);
}

export async function ensureFederatedAuth(db) {
  if (!initialized.has(db)) {
    initialized.set(db, initializeFederatedAuth(db).catch(error => {
      initialized.delete(db);
      throw error;
    }));
  }
  await initialized.get(db);
}

async function userForIdentity(db, provider, subject) {
  return db.prepare(`SELECT u.id, u.banned, i.email AS provider_email FROM ${identityTables[provider]} AS i JOIN users AS u ON u.id=i.user_id WHERE i.subject=?`)
    .bind(subject).first();
}

export async function signInOrBeginRegistration(db, { provider, subject, email, readEmail, legacyQQClient = false }, createSession) {
  const isQQ = provider === 'qq';
  const user = await userForIdentity(db, provider, subject);
  if (user) {
    if (user.banned) return authError('account_unavailable', '此账号目前不可用', 403);
    if (isQQ && legacyQQClient && !user.provider_email) {
      return authError('qq_update_required', '请更新 Covey 后登录此 QQ 账号。', 409);
    }
    return authJSON({ token: await createSession(db, user.id) });
  }
  const contactEmail = email ?? await readEmail?.();
  if (!contactEmail && !isQQ) {
    const [code, detail] = verificationErrors[provider];
    return authError(code, detail, 422);
  }
  await ensureFederatedAuth(db);
  const now = Date.now();
  const token = randomToken();
  await db.prepare('DELETE FROM federated_signups WHERE token_hash IN (SELECT token_hash FROM federated_signups WHERE expires_at<=? ORDER BY expires_at LIMIT 128)')
    .bind(now).run();
  await db.prepare('INSERT INTO federated_signups(token_hash,provider,subject,email,expires_at) VALUES(?,?,?,?,?)')
    .bind(await digest(token), provider, subject, isQQ ? '' : contactEmail, now + registrationTTL).run();
  // Older QQ clients require a populated profile email before accepting a session.
  const response = { registration_token: token };
  if (isQQ) {
    if (legacyQQClient) response.requires_email_verification = true;
    else response.allows_email_verification = true;
  }
  return authJSON(response, 202);
}

const expired = () => authError('registration_expired', '授权已过期，请重新授权后注册。', 401);
const registered = () => authError('identity_registered', '此账号已注册，请重新登录。', 409);
const invalidEmail = () => authError('invalid_email', '邮箱格式不正确');
const invalidCode = () => authError('invalid_code', '验证码错误或已过期');
const readEmail = value => typeof value === 'string' ? value.trim().toLowerCase() : '';

export async function sendQQRegistrationCode(request, env) {
  const body = await readAuthBody(request);
  if (typeof body.registration_token !== 'string' || !tokenPattern.test(body.registration_token)) return expired();
  const email = readEmail(body.email);
  if (!isValidEmail(email)) return invalidEmail();
  const db = env.DB;
  const tokenHash = await digest(body.registration_token);
  await ensureFederatedAuth(db);
  const proof = await db.prepare("SELECT 1 FROM federated_signups WHERE token_hash=? AND provider='qq' AND expires_at>?")
    .bind(tokenHash, Date.now()).first();
  if (!proof) return expired();
  return sendEmailCode(env, {
    request, email, key: qqCodeKey(tokenHash, email), cooldownIdentity: email,
    purpose: qqEmailPurpose, label: 'QQ 注册', userID: null,
  });
}

export async function completeFederatedRegistration(request, env, { createSession, makeSalt, hashPassword }) {
  if (request.method !== 'POST') return authError('method_not_allowed', '请求方法无效', 405);
  const db = env.DB;
  if (!await authLimit(db, `federated-signup:${request.headers.get('cf-connecting-ip') || 'local'}`, 40)) {
    return authError('auth_rate_limited', '操作过于频繁，请稍后重试', 429);
  }
  const body = await readAuthBody(request);
  if (typeof body.registration_token !== 'string' || !tokenPattern.test(body.registration_token)) return expired();
  const username = registrationUsername(body.username);
  if (!username) return invalidUsername();
  await ensureFederatedAuth(db);

  const tokenHash = await digest(body.registration_token);
  const pendingProof = () => db.prepare('SELECT provider, subject, email FROM federated_signups WHERE token_hash=? AND expires_at>?')
    .bind(tokenHash, Date.now()).first();
  const proof = await pendingProof();
  if (!proof) return expired();
  const { provider, subject } = proof;
  if (await userForIdentity(db, provider, subject)) return registered();
  const nameTaken = () => db.prepare('SELECT id FROM users WHERE username=?').bind(username).first();
  if (await nameTaken()) return usernameTaken();

  const isQQ = provider === 'qq';
  if (isQQ && body.email != null && typeof body.email !== 'string') return invalidEmail();
  const email = isQQ ? readEmail(body.email) : proof.email;
  let emailProof;
  if (isQQ && email) {
    if (!isValidEmail(email)) return invalidEmail();
    if (typeof body.code !== 'string' || !/^\d{6}$/.test(body.code)) return invalidCode();
    emailProof = await verifyEmailCode(db, qqCodeKey(tokenHash, email), qqEmailPurpose, body.code);
    if (!emailProof) return invalidCode();
  }

  // The users.email key belongs to the email-login routes. A unique non-email key keeps
  // provider credentials and mailbox recovery separate, even when contact emails match.
  const accountKey = `federated:${randomToken()}`;
  const salt = await makeSalt();
  const hash = await hashPassword(randomToken(), salt);
  const now = Date.now();
  const codeMatch = 'email=? AND purpose=? AND code_hash=? AND sent_at=? AND expires_at>?';
  const codeFields = emailProof ? [qqCodeKey(tokenHash, email), qqEmailPurpose, emailProof.code_hash, emailProof.sent_at, now] : [];
  const checkEmail = emailProof ? ` AND EXISTS (SELECT 1 FROM auth_email_codes WHERE ${codeMatch})` : '';
  let result;
  try {
    [result] = await db.batch([
      db.prepare('INSERT INTO users(email,salt,hash,created_at,username) SELECT ?,?,?,?,? FROM federated_signups WHERE token_hash=? AND expires_at>?' + checkEmail)
        .bind(accountKey, salt, hash, new Date(now).toISOString(), username, tokenHash, now, ...codeFields),
      db.prepare(`INSERT INTO ${identityTables[provider]}(subject,user_id,email,created_at) SELECT ?,id,?,? FROM users WHERE email=?`)
        .bind(subject, email, now, accountKey),
      ...(email ? [db.prepare('INSERT INTO federated_account_contacts(user_id,email) SELECT id,? FROM users WHERE email=?')
        .bind(email, accountKey)] : []),
      ...(emailProof ? [db.prepare(`DELETE FROM auth_email_codes WHERE ${codeMatch} AND EXISTS (SELECT 1 FROM users WHERE email=?)`)
        .bind(...codeFields, accountKey)] : []),
      db.prepare('DELETE FROM federated_signups WHERE provider=? AND subject=? AND EXISTS (SELECT 1 FROM users WHERE email=?)')
        .bind(provider, subject, accountKey),
    ]);
  } catch (error) {
    if (await userForIdentity(db, provider, subject)) return registered();
    if (await nameTaken()) return usernameTaken();
    throw error;
  }
  if (!result.meta.changes) return emailProof && await pendingProof() ? invalidCode() : expired();
  return authJSON({ token: await createSession(db, result.meta.last_row_id) });
}
