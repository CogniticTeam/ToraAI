import { ensureMobile } from './mobile-platform.js';

// Apple push notifications for the iOS app.
// Device tokens live on mobile_devices (one row per signed-in install). Delivery itself runs in the
// self-hosted Node process (env.APNS), because APNs requires HTTP/2 and keeps the signing key out
// of the Worker.

export const pushEnvironments = new Set(['development', 'production']);
const deviceToken = /^[0-9a-f]{64,200}$/;
const BATCH = 200;

// 2026-12-25 00:00 and 2026-12-31 00:00 New York (EST, UTC-5), matching holiday-2026-pro.
const HOLIDAY_START = 1798174800000;
const HOLIDAY_END = 1798779600000;
const DAY = 86400000;

const ready = new WeakMap();
export function ensurePush(db) {
  if (!ready.has(db)) ready.set(db, (async () => {
    await ensureMobile(db);
    try { await db.prepare('ALTER TABLE mobile_devices ADD COLUMN push_environment TEXT').run(); }
    catch (error) { if (!String(error.message).includes('duplicate column')) throw error; }
    await db.batch([
      db.prepare('CREATE INDEX IF NOT EXISTS mobile_devices_push_token ON mobile_devices(token)'),
      db.prepare(`CREATE TABLE IF NOT EXISTS scheduled_pushes (
        id TEXT PRIMARY KEY,
        send_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL CHECK (expires_at > send_at),
        audience TEXT NOT NULL,
        title_key TEXT NOT NULL,
        body_key TEXT NOT NULL,
        link TEXT,
        claimed_at INTEGER,
        sent_count INTEGER NOT NULL DEFAULT 0
      )`),
    ]);
    await db.batch([
      // Text is looked up in the app's Localizable.strings, so each device shows its own language.
      db.prepare(`INSERT INTO scheduled_pushes(id, send_at, expires_at, audience, title_key, body_key, link) VALUES
        ('holiday-2026-pro-start', ?, ?, 'promotion:holiday-2026-pro', '节日 Pro 已开启', '即日起至 1 月 1 日 0:00（纽约时间），所有用户都可以免费使用 Pro 权益。', NULL),
        ('holiday-2026-pro-ending', ?, ?, 'promotion:holiday-2026-pro', '免费 Pro 将在 24 小时后结束', '节日 Pro 权益将于 1 月 1 日 0:00（纽约时间）结束，订阅后可继续使用 Pro。', 'cognitic-tora://event/subscription')
        ON CONFLICT(id) DO NOTHING`).bind(HOLIDAY_START, HOLIDAY_START + DAY / 2, HOLIDAY_END - DAY, HOLIDAY_END - 6 * 3600000),
    ]);
  })().catch(error => { ready.delete(db); throw error; }));
  return ready.get(db);
}

/** Validates the token fields of POST /mobile/devices. Returns null when the body has none. */
export function pushRegistration(body) {
  if (body.token === undefined || body.token === null) return null;
  if (body.token === '') return { clear: true };
  const token = typeof body.token === 'string' ? body.token.trim().toLowerCase() : '';
  if (!deviceToken.test(token) || !pushEnvironments.has(body.pushEnvironment)) return { invalid: true };
  return { token, environment: body.pushEnvironment };
}

/** Saves (or clears) this install's token. A token belongs to one account at a time. */
export async function savePushRegistration(db, userId, deviceId, registration) {
  await ensurePush(db);
  if (registration.clear) {
    await db.prepare('UPDATE mobile_devices SET token=NULL, push_environment=NULL WHERE user_id=? AND id=?').bind(userId, deviceId).run();
    return;
  }
  await db.batch([
    db.prepare('UPDATE mobile_devices SET token=NULL, push_environment=NULL WHERE token=? AND NOT (user_id=? AND id=?)').bind(registration.token, userId, deviceId),
    db.prepare('UPDATE mobile_devices SET token=?, push_environment=? WHERE user_id=? AND id=?').bind(registration.token, registration.environment, userId, deviceId),
  ]);
}

/** Signing out stops pushes to that install. */
export async function clearPushForSession(db, sessionHash) {
  await ensurePush(db);
  await db.prepare('UPDATE mobile_devices SET token=NULL, push_environment=NULL WHERE session_hash=?').bind(sessionHash).run();
}

async function devicesFor(db, { userId = null, promotionId = null, now = Date.now() }) {
  const { results } = await db.prepare(`SELECT DISTINCT d.token, d.push_environment AS environment FROM mobile_devices AS d
    WHERE d.platform = 'ios' AND d.token IS NOT NULL AND d.push_environment IS NOT NULL
      AND (? IS NULL OR d.user_id = ?)
      AND (? IS NULL OR (
        SELECT e.promotion_id FROM account_subscription_entitlements AS e
        WHERE e.user_id = d.user_id AND e.starts_at <= ? AND e.expires_at > ?
        ORDER BY e.plan_rank DESC, e.source_priority DESC, e.expires_at DESC LIMIT 1
      ) = ?)`).bind(userId, userId, promotionId, now, now, promotionId).all();
  return results;
}

/** Sends one alert to many devices and forgets tokens Apple says are no longer valid. */
export async function deliver(env, devices, aps, extra = {}) {
  if (!env.APNS || !devices.length) return { sent: 0, failed: 0, removed: 0, configured: !!env.APNS };
  let sent = 0, failed = 0;
  const stale = [];
  for (let index = 0; index < devices.length; index += BATCH) {
    const chunk = devices.slice(index, index + BATCH);
    const notifications = chunk.map(device => ({
      token: device.token, environment: device.environment, payload: { aps, ...extra },
      expiration: Math.floor(Date.now() / 1000) + 86400,
    }));
    let results = [];
    try {
      const response = await env.APNS.fetch('https://apns.internal/send', {
        method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ notifications }),
      });
      if (response.ok) ({ results = [] } = await response.json());
    } catch { /* Counted as failures below. */ }
    chunk.forEach((device, i) => {
      const result = results[i];
      if (result?.status === 200) { sent += 1; return; }
      failed += 1;
      if (result?.status === 410 || (result?.status === 400 && ['BadDeviceToken', 'DeviceTokenNotForTopic'].includes(result.reason))) stale.push(device.token);
    });
  }
  if (stale.length) {
    await env.DB.batch(stale.map(token => env.DB.prepare('UPDATE mobile_devices SET token=NULL, push_environment=NULL WHERE token=?').bind(token)));
  }
  return { sent, failed, removed: stale.length, configured: true };
}

/** Pushes an admin message to the iPhones of its recipients (one account, or everyone). */
export async function pushAccountMessage(env, { target, title, body }) {
  await ensurePush(env.DB);
  const devices = await devicesFor(env.DB, { userId: target ?? null });
  const text = body.length > 600 ? body.slice(0, 599) + '…' : body;
  return deliver(env, devices, { alert: { title, body: text }, sound: 'default', 'thread-id': 'tora-messages' });
}

/** Runs the scheduled pushes whose time has come. Each one is claimed once, so it never repeats. */
export async function runScheduledPushes(env, now = Date.now()) {
  if (!env.APNS) return [];
  await ensurePush(env.DB);
  const { results: due } = await env.DB.prepare('SELECT * FROM scheduled_pushes WHERE claimed_at IS NULL AND send_at <= ? AND expires_at > ? ORDER BY send_at')
    .bind(now, now).all();
  const report = [];
  for (const push of due) {
    const claimed = await env.DB.prepare('UPDATE scheduled_pushes SET claimed_at=? WHERE id=? AND claimed_at IS NULL').bind(now, push.id).run();
    if (!claimed.meta.changes) continue;
    const promotionId = push.audience.startsWith('promotion:') ? push.audience.slice('promotion:'.length) : null;
    if (push.audience !== 'all' && !promotionId) continue;
    const devices = await devicesFor(env.DB, { promotionId, now });
    const result = await deliver(env, devices,
      { alert: { 'title-loc-key': push.title_key, 'loc-key': push.body_key }, sound: 'default', 'thread-id': 'tora-promotion' },
      push.link ? { link: push.link } : {});
    await env.DB.prepare('UPDATE scheduled_pushes SET sent_count=? WHERE id=?').bind(result.sent, push.id).run();
    report.push({ id: push.id, ...result });
  }
  return report;
}
