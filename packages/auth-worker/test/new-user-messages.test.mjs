import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { editMessage, ensureMessageCampaigns, sendMessage, listSentMessages, recallMessage } from '../src/admin-messages.js';

async function fixture() {
  const sqlite = new DatabaseSync(':memory:');
  sqlite.exec(`CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT, email TEXT);
    CREATE TABLE account_messages (id TEXT PRIMARY KEY, user_id INTEGER, title TEXT, body TEXT, created_at TEXT, batch_id TEXT, recalled_at TEXT);
    CREATE TABLE message_translations (message_id TEXT, target_language TEXT, title TEXT, body TEXT);
    CREATE TABLE admin_audit (action TEXT, user_id INTEGER, detail TEXT, created_at TEXT);`);
  const DB = {
    prepare(sql) {
      const statement = args => ({
        bind: (...values) => statement(values),
        first: async () => sqlite.prepare(sql).get(...args) || null,
        all: async () => ({ results: sqlite.prepare(sql).all(...args) }),
        run: async () => ({ meta: sqlite.prepare(sql).run(...args) }),
      });
      return statement([]);
    },
    async batch(statements) {
      sqlite.exec('BEGIN');
      try { const results = []; for (const statement of statements) results.push(await statement.run()); sqlite.exec('COMMIT'); return results; }
      catch (error) { sqlite.exec('ROLLBACK'); throw error; }
    },
  };
  const pushes = [];
  const env = { DB, ACCOUNT_EVENTS: { idFromName: name => name, get: () => ({ fetch: async (_, request) => { pushes.push(JSON.parse(request.body)); return Response.json({ delivered: 0 }); } }) } };
  await ensureMessageCampaigns(DB);
  const add = id => sqlite.prepare('INSERT INTO users VALUES (?, ?, ?)').run(id, 'user' + id, `user${id}@example.invalid`);
  const inbox = id => sqlite.prepare('SELECT * FROM account_messages WHERE user_id = ? AND recalled_at IS NULL').all(id);
  const send = includeNewUsers => sendMessage(env, { target: null, title: '通知', body: '正文', includeNewUsers });
  return { sqlite, env, add, inbox, send, pushes };
}

test('勾选仅补发给之后创建的用户，每人一次；不勾选不补发', async () => {
  const f = await fixture();
  try {
    f.add(1);
    const persistent = await f.send(true); assert.equal(persistent.data.recipients, 1);
    await f.send(false); assert.equal(f.inbox(1).length, 2);
    f.add(2); assert.equal(f.inbox(2).length, 1);
    assert.equal(f.inbox(2)[0].batch_id, persistent.data.dispatchId);
    f.sqlite.exec("UPDATE users SET username = 'renamed' WHERE id = 2");
    await ensureMessageCampaigns(f.env.DB);
    assert.equal(f.inbox(2).length, 1);
    const history = await listSentMessages(f.env, 0);
    const row = history.messages.find(m => m.dispatch_id === persistent.data.dispatchId);
    assert.equal(row.recipients, 2); assert.equal(row.include_new_users, 1);
  } finally { f.sqlite.close(); }
});
test('撤回同时清除已有收件，停止新用户发放，重复撤回不重复审计', async () => {
  const f = await fixture();
  try {
    f.add(1); const sent = await f.send(true); f.add(2);
    const recalled = await recallMessage(f.env, sent.data.dispatchId);
    assert.equal(recalled.data.recalled, 2);
    assert.equal(f.inbox(1).length, 0); assert.equal(f.inbox(2).length, 0);
    f.add(3); assert.equal(f.inbox(3).length, 0);
    assert.equal((await recallMessage(f.env, sent.data.dispatchId)).data.recalled, 0);
    assert.equal(f.sqlite.prepare("SELECT count(*) AS total FROM admin_audit WHERE action='message-recall'").get().total, 1);
    assert.ok((await listSentMessages(f.env, 0)).messages[0].recalled_at);
  } finally { f.sqlite.close(); }
});
test('编辑整批消息同步已有和未来收件人，清除旧译文且不能编辑已撤回消息', async () => {
  const f = await fixture();
  try {
    f.add(1); const sent = await f.send(true);
    const original = f.inbox(1)[0];
    f.sqlite.prepare('INSERT INTO message_translations VALUES (?, ?, ?, ?)').run(original.id, 'en', 'Old translation', 'Old body');
    const result = await editMessage(f.env, sent.data.dispatchId, '更新后的通知', '更新后的正文');
    assert.equal(result.status, 200); assert.equal(result.data.updated, 1);
    assert.equal(f.inbox(1)[0].title, '更新后的通知');
    assert.equal(f.sqlite.prepare('SELECT count(*) AS total FROM message_translations').get().total, 0);
    f.add(2); assert.equal(f.inbox(2)[0].body, '更新后的正文');
    assert.equal((await listSentMessages(f.env, 0)).messages[0].title, '更新后的通知');
    assert.equal(f.sqlite.prepare("SELECT count(*) AS total FROM admin_audit WHERE action = 'message-edit'").get().total, 1);
    assert.equal(f.pushes.at(-1).event.type, 'messages-changed');
    await recallMessage(f.env, sent.data.dispatchId);
    assert.equal((await editMessage(f.env, sent.data.dispatchId, '不应生效', '正文')).status, 409);
  } finally { f.sqlite.close(); }
});
test('零用户也可发布给后续用户，并能在历史中找到和撤回', async () => {
  const f = await fixture();
  try {
    const sent = await f.send(true); assert.equal(sent.status, 200); assert.equal(sent.data.recipients, 0);
    const history = await listSentMessages(f.env, 0); assert.equal(history.messages.length, 1); assert.equal(history.messages[0].include_new_users, 1);
    await recallMessage(f.env, sent.data.dispatchId); f.add(1); assert.equal(f.inbox(1).length, 0);
    const next = await f.send(true); f.add(2); assert.equal(f.inbox(2)[0].batch_id, next.data.dispatchId);
  } finally { f.sqlite.close(); }
});
test('兼容旧消息撤回，定向消息不会补发给新用户', async () => {
  const f = await fixture();
  try {
    f.add(1);
    f.sqlite.exec("INSERT INTO account_messages (id,user_id,title,body,created_at) VALUES ('legacy',1,'旧通知','正文','2026-09-21')");
    assert.equal((await editMessage(f.env, 'legacy', '旧通知已改', '改后的正文')).data.updated, 1);
    assert.equal(f.inbox(1)[0].title, '旧通知已改');
    await sendMessage(f.env, { target: 1, title: '私人通知', body: '仅本人可见', includeNewUsers: false });
    const history = await listSentMessages(f.env, 0); assert.equal(history.messages.length, 2);
    assert.equal((await recallMessage(f.env, 'legacy')).data.recalled, 1);
    f.add(2); assert.equal(f.inbox(2).length, 0);
  } finally { f.sqlite.close(); }
});

test('platform stays with the dispatch, future recipients, history and realtime events', async t => {
  const f = await fixture();
  t.after(() => f.sqlite.close());
  f.add(1);
  const send = (platform, includeNewUsers) => sendMessage(f.env, {target:null,title:platform,body:'fixture',includeNewUsers,platform});
  const app = await send('app', true);
  const desktop = await send('desktop', false);
  const legacy = await f.send(false);
  f.add(2);
  assert.deepEqual(f.inbox(2).map(row => row.platform), ['app']);
  const ids = (await listSentMessages(f.env, 0, 'desktop')).messages.map(row => row.dispatch_id);
  assert.deepEqual(new Set(ids), new Set([desktop.data.dispatchId, legacy.data.dispatchId]));
  assert.deepEqual(new Set((await listSentMessages(f.env, 0, 'app')).messages.map(row => row.dispatch_id)), new Set([app.data.dispatchId, legacy.data.dispatchId]));
  await editMessage(f.env, app.data.dispatchId, '更新后的 App 通知', '更新后的正文');
  await recallMessage(f.env, desktop.data.dispatchId);
  assert.deepEqual(f.pushes.map(push => push.event.platform), ['app','desktop','all','app','desktop']);
});
