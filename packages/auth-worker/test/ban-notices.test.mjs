// 封禁/解封邮件通知：用 node:sqlite 模拟 D1，mock Resend，不发真实邮件。
import assert from 'node:assert/strict';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { runBanNotices, banEmail, restoreEmail } from '../regional-layers/ban-notices/tora-ban-notices.mjs';
import { codeEmail, codePurpose, welcomeEmail, handleCodePage } from '../regional-layers/ban-notices/tora-mail-en.mjs';

const CJK = /[\u3400-\u9fff\uff00-\uffef]/;

function d1() {
  const sqlite = new DatabaseSync(':memory:');
  const stmt = (sql, args = []) => ({
    bind: (...next) => stmt(sql, next),
    first: async () => sqlite.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: sqlite.prepare(sql).all(...args) }),
    run: async () => { const r = sqlite.prepare(sql).run(...args); return { meta: { changes: r.changes } }; },
  });
  return { prepare: (sql) => stmt(sql), sqlite };
}

function setup() {
  const db = d1();
  db.sqlite.exec(`CREATE TABLE users(id INTEGER PRIMARY KEY, email TEXT, banned INTEGER NOT NULL DEFAULT 0, ban_reason TEXT NOT NULL DEFAULT '');
    CREATE TABLE federated_account_contacts(user_id INTEGER PRIMARY KEY, email TEXT);
    CREATE TABLE enforcement_cases(id TEXT PRIMARY KEY,user_id INTEGER NOT NULL,status TEXT NOT NULL,reason TEXT NOT NULL,level INTEGER NOT NULL DEFAULT 2,ban_until INTEGER,permanent INTEGER NOT NULL DEFAULT 0,created_at INTEGER NOT NULL);
    INSERT INTO users(id,email) VALUES (1,'a@example.com'),(2,'b@example.com'),(3,'apple-relay'),(4,'d@example.com'),(5,'e@example.com');
    INSERT INTO federated_account_contacts(user_id,email) VALUES (3,'c@example.com');`);
  const sent = [];
  let fail = false;
  globalThis.fetch = async (url, init) => {
    assert.equal(url, 'https://api.resend.com/emails');
    const body = JSON.parse(init.body);
    if (fail) return new Response('{}', { status: 500 });
    sent.push(body);
    return Response.json({ id: 'email-' + sent.length });
  };
  return { db, env: { DB: db, RESEND_API_KEY: 'test-key' }, sent, setFail: (v) => { fail = v; } };
}

const T0 = Date.UTC(2026, 11, 8, 12);
const MIN = 60000, DAY = 86400000;

test('first run seeds existing bans without emailing', async () => {
  const { db, env, sent } = setup();
  db.sqlite.exec("UPDATE users SET banned=1, ban_reason='old' WHERE id=1");
  const r = await runBanNotices(env, T0);
  assert.equal(r.seeded, 1);
  assert.equal(sent.length, 0);
  await runBanNotices(env, T0 + MIN);
  assert.equal(sent.length, 0, 'already-banned accounts are not emailed later either');
});

test('manual ban and manual unban each send one email', async () => {
  const { db, env, sent } = setup();
  await runBanNotices(env, T0);
  db.sqlite.exec("UPDATE users SET banned=1, ban_reason='Posting prohibited content <x>' WHERE id=2");
  await runBanNotices(env, T0 + MIN);
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0].to, ['b@example.com']);
  assert.equal(sent[0].from, 'Covey <noreply@cogniticteam.com>');
  assert.match(sent[0].subject, /is on hold/);
  assert.match(sent[0].html, /Posting prohibited content &lt;x&gt;/, 'reason is HTML-escaped');
  assert.match(sent[0].html, /Log in to request a review/);
  assert.match(sent[0].html, /Reference: TS-/);
  await runBanNotices(env, T0 + 2 * MIN);
  assert.equal(sent.length, 1, 'no duplicate while still banned');
  db.sqlite.exec("UPDATE users SET banned=0, ban_reason='' WHERE id=2");
  await runBanNotices(env, T0 + 3 * MIN);
  assert.equal(sent.length, 2);
  assert.match(sent[1].subject, /has been restored/);
  assert.match(sent[1].html, /Open Covey/);
});

test('automatic suspension emails; natural expiry is silent; revoke emails', async () => {
  const { db, env, sent } = setup();
  await runBanNotices(env, T0);
  // 等级 1 只限流（无 ban_until），不算封禁
  db.sqlite.prepare("INSERT INTO enforcement_cases VALUES ('lim',4,'automatic','限流',1,NULL,0,?)").run(T0);
  db.sqlite.prepare("INSERT INTO enforcement_cases VALUES ('c1',4,'automatic','持续超出公平使用阈值',2,?,0,?)").run(T0 + 7 * DAY, T0 + MIN);
  await runBanNotices(env, T0 + 2 * MIN);
  assert.equal(sent.length, 1);
  assert.match(sent[0].html, /we have put your access to Covey on hold/);
  assert.match(sent[0].html, /on hold until \w+ \d+, \d{4}.* UTC/);
  assert.match(sent[0].html, /Reference: TS-c1/);
  await runBanNotices(env, T0 + 8 * DAY);
  assert.equal(sent.length, 1, 'expiry does not send a restore email');

  db.sqlite.prepare("INSERT INTO enforcement_cases VALUES ('c2',5,'automatic','持续超出公平使用阈值',3,?,0,?)").run(T0 + 30 * DAY, T0 + 8 * DAY);
  await runBanNotices(env, T0 + 8 * DAY + MIN);
  assert.equal(sent.length, 2);
  db.sqlite.exec("UPDATE enforcement_cases SET status='revoked' WHERE id='c2'"); // 管理员撤销或申诉通过
  await runBanNotices(env, T0 + 8 * DAY + 2 * MIN);
  assert.equal(sent.length, 3);
  assert.deepEqual(sent[2].to, ['e@example.com']);
  assert.match(sent[2].subject, /has been restored/);
});

test('permanent ban wording, federated contact address, and retry on failure', async () => {
  const { db, env, sent, setFail } = setup();
  await runBanNotices(env, T0);
  db.sqlite.prepare("INSERT INTO enforcement_cases VALUES ('p1',3,'confirmed','多次违规',3,NULL,1,?)").run(T0);
  setFail(true);
  await runBanNotices(env, T0 + MIN);
  assert.equal(sent.length, 0);
  const failed = db.sqlite.prepare("SELECT status FROM ban_notice_log WHERE user_id=3").all();
  assert.deepEqual(failed.map((r) => r.status), ['failed']);
  setFail(false);
  await runBanNotices(env, T0 + 2 * MIN);
  assert.equal(sent.length, 1, 'retried next run');
  assert.deepEqual(sent[0].to, ['c@example.com']);
  assert.match(sent[0].html, /permanently suspended your access/);
  await runBanNotices(env, T0 + 3 * MIN);
  assert.equal(sent.length, 1);
});

test('gives up after five failed attempts', async () => {
  const { db, env, sent, setFail } = setup();
  await runBanNotices(env, T0);
  db.sqlite.exec("UPDATE users SET banned=1 WHERE id=1");
  setFail(true);
  for (let i = 1; i <= 6; i++) await runBanNotices(env, T0 + i * MIN);
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) n FROM ban_notice_log WHERE status='failed'").get().n, 5);
  setFail(false);
  await runBanNotices(env, T0 + 10 * MIN);
  assert.equal(sent.length, 0);
});

test('templates render standalone', () => {
  assert.match(banEmail({ manual: true, manualReason: '', latestCase: null, reference: 'TS-x' }).html, /^<!DOCTYPE html>/);
  assert.match(restoreEmail({ reference: 'TS-y' }).html, /we apologize for the disruption/);
});

test('every template is English only', async () => {
  const { env } = setup();
  const all = [
    banEmail({ manual: true, manualReason: 'spam', latestCase: null, reference: 'TS-a' }),
    banEmail({ manual: true, manualReason: '发布违规内容', latestCase: null, reference: 'TS-z' }),
    banEmail({ manual: false, latestCase: { id: 'c', permanent: false, ban_until: T0 + DAY }, reference: 'TS-b' }),
    restoreEmail({ reference: 'TS-c' }),
    welcomeEmail(),
    ...(await Promise.all(['注册', '重置密码', '登录', '注销', 'QQ 注册', 'signup', 'whatever'].map((l) => codeEmail(env, l, '123456')))),
  ];
  for (const m of all) { assert.doesNotMatch(m.subject, CJK, m.subject); assert.doesNotMatch(m.html, CJK, m.subject); }
});

test('verification code purposes map from the legacy labels', () => {
  assert.deepEqual(['注册', '重置密码', '登录', '注销', 'QQ 注册', 'x'].map(codePurpose), ['signup', 'reset', 'login', 'delete', 'signup', 'verify']);
});

test('code email carries a one-time link, never the code', async () => {
  const { env, db } = setup();
  const m = await codeEmail(env, '登录', '654321');
  assert.equal(m.subject, 'Secure link to sign in to Covey');
  assert.doesNotMatch(m.html, /654321/);
  assert.match(m.html, /This link expires in 10 minutes/);
  const href = m.html.match(/href="(https:\/\/api\.cogniticteam\.com\/email-code\/[A-Za-z0-9_-]{43})"/)[1];
  // The database holds neither the code nor the token in the clear.
  const row = db.sqlite.prepare('SELECT * FROM email_code_links').get();
  assert.doesNotMatch(JSON.stringify(row), /654321/);
  assert.ok(!JSON.stringify(row).includes(href.split('/').pop()));

  const first = await handleCodePage(new Request(href), env);
  assert.equal(first.status, 200);
  assert.equal(first.headers.get('cache-control'), 'no-store');
  const intro = await first.text();
  assert.match(intro, /This sign-in is for the Covey app/);
  assert.match(intro, /Sign in with verification code/);
  assert.doesNotMatch(intro, /654321/, 'GET (e.g. a mail scanner) does not reveal the code');

  const shown = await (await handleCodePage(new Request(href, { method: 'POST' }), env)).text();
  assert.match(shown, /654321/);
  assert.match(shown, /Enter this code in the Covey app to finish signing in/);
  assert.doesNotMatch(shown, CJK);
});

test('expired, unknown and malformed links show the expired page', async () => {
  const { env, db } = setup();
  const m = await codeEmail(env, 'reset', '111222');
  const href = m.html.match(/href="([^"]*email-code[^"]*)"/)[1];
  db.sqlite.exec('UPDATE email_code_links SET expires_at=0');
  for (const url of [href, href.slice(0, -1) + (href.endsWith('A') ? 'B' : 'A'), 'https://api.cogniticteam.com/email-code/x', 'https://api.cogniticteam.com/email-code/']) {
    const res = await handleCodePage(new Request(url, { method: 'POST' }), env);
    assert.equal(res.status, 410, url);
    const html = await res.text();
    assert.match(html, /This link has expired/);
    assert.doesNotMatch(html, /111222/);
  }
});
