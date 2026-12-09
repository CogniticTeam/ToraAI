// 账号封禁 / 解封邮件通知（区域服务器的独立层，serve.mjs 每 10 秒调用一次）。邮件一律英文，模板在 tora-mail-en.mjs。
//
// 不改动任何封禁逻辑，只比对数据库状态：
//   封禁来源 = users.banned=1（后台手动封禁）或仍生效的暂停类处置案件
//             （enforcement_cases 状态为 automatic/confirmed，且 permanent=1 或 ban_until 未到期）。
//   未封禁 → 已封禁：发送“访问已暂停”邮件（自动或手动封禁都会发）。
//   已封禁 → 未封禁：只有人工解除才发送“访问已恢复”邮件——
//             后台取消手动封禁（users.banned 变为 0），或案件被撤销/申诉通过（status='revoked'）。
//             暂停期限自然到期不发信。
// 首次运行只记录当前状态，不给已经被封禁的历史账号补发邮件。
// 发送失败下次继续重试，最多 5 次；每轮最多发 20 封。

import { FROM, banEmail, restoreEmail } from "./tora-mail-en.mjs";

export { banEmail, restoreEmail };
const MAX_SENDS_PER_RUN = 20;
const MAX_ATTEMPTS = 5;

const schema = [
  `CREATE TABLE IF NOT EXISTS ban_notice_state(
    user_id INTEGER PRIMARY KEY,
    banned INTEGER NOT NULL,
    manual INTEGER NOT NULL DEFAULT 0,
    case_ids TEXT NOT NULL DEFAULT '[]',
    attempts INTEGER NOT NULL DEFAULT 0,
    last_event TEXT NOT NULL DEFAULT '',
    last_reference TEXT NOT NULL DEFAULT '',
    updated_at INTEGER NOT NULL)`,
  'CREATE TABLE IF NOT EXISTS ban_notice_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
  `CREATE TABLE IF NOT EXISTS ban_notice_log(
    id TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL,
    kind TEXT NOT NULL,
    email TEXT NOT NULL,
    status TEXT NOT NULL,
    detail TEXT NOT NULL DEFAULT '',
    created_at INTEGER NOT NULL)`,
];

const schemaReady = new WeakSet(); // 每个 DB 绑定只建一次表
const ACTIVE = "status IN ('automatic','confirmed')";
const isValidEmail = (value) => typeof value === 'string' && value.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);

async function tableExists(db, name) {
  return !!(await db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?").bind(name).first());
}

/** Current ban causes per user: { manual, manualReason, cases:[{id,permanent,ban_until,reason}] } */
async function currentBans(db, now) {
  const map = new Map();
  const entry = (id) => { if (!map.has(id)) map.set(id, { manual: false, manualReason: '', cases: [] }); return map.get(id); };
  const manual = await db.prepare("SELECT id, ban_reason FROM users WHERE banned=1").bind().all();
  for (const row of manual.results || []) { const e = entry(row.id); e.manual = true; e.manualReason = row.ban_reason || ''; }
  if (await tableExists(db, 'enforcement_cases')) {
    const cases = await db.prepare(`SELECT id, user_id, permanent, ban_until, reason, created_at FROM enforcement_cases WHERE ${ACTIVE} AND (permanent=1 OR ban_until>?) ORDER BY created_at DESC, id DESC`).bind(now).all();
    for (const row of cases.results || []) entry(row.user_id).cases.push({ id: row.id, permanent: !!row.permanent, ban_until: row.ban_until, reason: row.reason || '' });
  }
  return map;
}

async function contactEmail(db, userId) {
  let row = null;
  if (await tableExists(db, 'federated_account_contacts')) {
    row = await db.prepare('SELECT COALESCE(c.email,u.email) AS email FROM users u LEFT JOIN federated_account_contacts c ON c.user_id=u.id WHERE u.id=?').bind(userId).first();
  } else {
    row = await db.prepare('SELECT email FROM users WHERE id=?').bind(userId).first();
  }
  return isValidEmail(row?.email) ? row.email : '';
}

async function send(env, to, { subject, html }) {
  if (!env.RESEND_API_KEY) return { ok: false, detail: 'RESEND_API_KEY missing' };
  try {
    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: { authorization: `Bearer ${env.RESEND_API_KEY}`, 'content-type': 'application/json' },
      signal: AbortSignal.timeout(10000),
      body: JSON.stringify({ from: FROM, to: [to], subject, html }),
    });
    if (res.ok) { const body = await res.json().catch(() => ({})); return { ok: true, detail: body?.id || '' }; }
    return { ok: false, detail: 'HTTP ' + res.status };
  } catch (error) { return { ok: false, detail: error?.name || 'fetch failed' }; }
}

async function log(db, userId, kind, email, result, now) {
  await db.prepare('INSERT INTO ban_notice_log(id,user_id,kind,email,status,detail,created_at) VALUES(?,?,?,?,?,?,?)')
    .bind(crypto.randomUUID(), userId, kind, email, result.ok ? 'sent' : result.skipped ? 'skipped' : 'failed', String(result.detail || '').slice(0, 200), now).run();
}

/** One pass: compare current ban state with what was last notified, and email the transitions. */
let inFlight = null;

/** 每 10 秒调用一次；上一轮还没跑完（比如在等 Resend）时直接跳过，避免重复发信。 */
export async function runBanNotices(env, now = Date.now()) {
  if (inFlight) return { busy: true };
  inFlight = runOnce(env, now);
  try { return await inFlight; } finally { inFlight = null; }
}

async function runOnce(env, now) {
  const db = env.DB;
  if (!db) return { skipped: true };
  if (!schemaReady.has(db)) { for (const sql of schema) await db.prepare(sql).bind().run(); schemaReady.add(db); }
  const bans = await currentBans(db, now);
  const stateRows = (await db.prepare('SELECT * FROM ban_notice_state').bind().all()).results || [];
  const state = new Map(stateRows.map((row) => [row.user_id, row]));
  const seeded = !!(await db.prepare("SELECT value FROM ban_notice_meta WHERE key='seeded'").bind().first());
  const save = (userId, banned, cur, attempts, event, reference) => db.prepare(
    `INSERT INTO ban_notice_state(user_id,banned,manual,case_ids,attempts,last_event,last_reference,updated_at) VALUES(?,?,?,?,?,?,?,?)
     ON CONFLICT(user_id) DO UPDATE SET banned=excluded.banned,manual=excluded.manual,case_ids=excluded.case_ids,attempts=excluded.attempts,last_event=excluded.last_event,last_reference=excluded.last_reference,updated_at=excluded.updated_at`)
    .bind(userId, banned ? 1 : 0, cur?.manual ? 1 : 0, JSON.stringify((cur?.cases || []).map((c) => c.id)), attempts, event, reference, now).run();

  if (!seeded) {
    for (const [userId, cur] of bans) await save(userId, true, cur, 0, 'seed', '');
    await db.prepare("INSERT OR REPLACE INTO ban_notice_meta(key,value) VALUES('seeded',?)").bind(String(now)).run();
    return { seeded: bans.size, sent: 0 };
  }

  let sends = 0;
  const summary = { banned: 0, restored: 0, silent: 0, failed: 0 };
  const ids = new Set([...bans.keys(), ...stateRows.filter((r) => r.banned).map((r) => r.user_id)]);
  for (const userId of ids) {
    const cur = bans.get(userId) || null;
    const prev = state.get(userId) || null;
    const nowBanned = !!cur;
    const wasBanned = !!prev?.banned;
    if (nowBanned && wasBanned) {
      // 封禁原因变化（比如手动封禁后又叠加案件）时只更新记录，不重复发信。
      const caseIds = JSON.stringify(cur.cases.map((c) => c.id));
      if (caseIds !== prev.case_ids || (cur.manual ? 1 : 0) !== prev.manual) await save(userId, true, cur, prev.attempts, prev.last_event, prev.last_reference);
      continue;
    }
    if (!nowBanned && !wasBanned) continue;

    let kind;
    if (nowBanned) kind = 'ban';
    else {
      // 只有人工解除才通知：手动封禁被取消，或案件被撤销 / 申诉通过。
      let manualRelease = !!prev.manual;
      const prevCases = (() => { try { return JSON.parse(prev.case_ids || '[]'); } catch { return []; } })();
      if (!manualRelease && prevCases.length && await tableExists(db, 'enforcement_cases')) {
        const marks = prevCases.map(() => '?').join(',');
        const revoked = await db.prepare(`SELECT 1 FROM enforcement_cases WHERE id IN (${marks}) AND status='revoked' LIMIT 1`).bind(...prevCases).first();
        manualRelease = !!revoked;
      }
      if (!manualRelease) { await save(userId, false, null, 0, 'expired', ''); summary.silent++; continue; }
      kind = 'restore';
    }

    if (sends >= MAX_SENDS_PER_RUN) continue; // 下一轮继续
    const email = await contactEmail(db, userId);
    const reference = 'TS-' + (nowBanned && !cur.manual && cur.cases[0]?.id ? cur.cases[0].id : crypto.randomUUID());
    if (!email) {
      await log(db, userId, kind, '', { skipped: true, detail: 'no email' }, now);
      await save(userId, nowBanned, cur, 0, kind + ':no-email', reference);
      continue;
    }
    const message = kind === 'ban'
      ? banEmail({ manual: cur.manual, manualReason: cur.manualReason, latestCase: cur.cases[0], reference })
      : restoreEmail({ reference });
    sends++;
    const result = await send(env, email, message);
    await log(db, userId, kind, email, result, now);
    if (result.ok) {
      await save(userId, nowBanned, cur, 0, kind, reference);
      summary[kind === 'ban' ? 'banned' : 'restored']++;
    } else {
      const attempts = (prev?.attempts || 0) + 1;
      summary.failed++;
      if (attempts >= MAX_ATTEMPTS) await save(userId, nowBanned, cur, 0, kind + ':gave-up', reference);
      else if (prev) await save(userId, wasBanned, wasBanned ? { manual: !!prev.manual, cases: JSON.parse(prev.case_ids || '[]').map((id) => ({ id })) } : null, attempts, prev.last_event, prev.last_reference);
      else await save(userId, false, null, attempts, '', '');
    }
  }
  return summary;
}
