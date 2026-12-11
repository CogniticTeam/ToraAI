import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {test} from 'node:test';
import {ensureDesktopQRSchema, handleDesktopQR} from '../src/desktop-qr-auth.js';

test('mobile approval signs desktop into the same email-less account and the QR cannot redeem a session', async t => {
  const sql = new DatabaseSync(':memory:');
  t.after(() => sql.close());
  sql.exec(`
    CREATE TABLE users(id INTEGER PRIMARY KEY, email TEXT NOT NULL, username TEXT NOT NULL, banned INT NOT NULL DEFAULT 0);
    CREATE TABLE sessions(token TEXT PRIMARY KEY, user_id INT NOT NULL, expires_at INT NOT NULL);
    CREATE TABLE auth_flow_limits(id TEXT PRIMARY KEY, window INT NOT NULL, total INT NOT NULL);
    CREATE TABLE qq_identities(user_id INTEGER NOT NULL);
    INSERT INTO qq_identities VALUES(1);
    INSERT INTO users VALUES(1,'','qq-account',0),(2,'other@example.test','other',0);
  `);
  const DB = {
    prepare(statement) {
      function bound(...args) {
        return {
          first: () => sql.prepare(statement).get(...args),
          run: () => ({meta:{changes:sql.prepare(statement).run(...args).changes}}),
        };
      }
      return { ...bound(), bind: bound };
    },
    batch(statements) {
      sql.exec('BEGIN');
      try {
        const result = statements.map(statement => statement.run());
        sql.exec('COMMIT');
        return result;
      } catch (error) { sql.exec('ROLLBACK'); throw error; }
    },
  };
  await ensureDesktopQRSchema(DB);
  const user = {id:1};
  const call = (action, value = {}, caller = null) => handleDesktopQR(
    new Request('https://tora.invalid/auth/desktop-qr/' + action, {method:'POST',body:JSON.stringify(value)}),
    {DB}, caller, 3600000,
  );
  const flow = await (await call('start')).json();
  assert.match(flow.code, /^\d{6}$/);
  const scanToken = flow.qr.split('/').at(-1);
  assert.notEqual(scanToken, flow.deviceToken);
  assert.equal((await (await call('poll', {deviceToken:scanToken})).json()).status, 'expired');
  assert.equal((await (await call('poll', {deviceToken:flow.deviceToken})).json()).status, 'pending');
  assert.equal((await call('approve', {scanToken})).status, 401);
  assert.equal((await (await call('inspect', {scanToken}, user)).json()).code, flow.code);
  assert.equal((await call('approve', {scanToken}, user)).status, 200);
  assert.equal((await call('approve', {scanToken}, {id:2})).status, 409);
  const poll = () => call('poll', {deviceToken:flow.deviceToken}).then(response => response.json());
  const [first, retry] = await Promise.all([poll(), poll()]);
  assert.equal(first.status, 'approved');
  assert.deepEqual(first, retry);
  assert.equal(sql.prepare('SELECT user_id FROM sessions WHERE token=?').get(first.token).user_id, 1);
  assert.equal(sql.prepare('SELECT count(*) n FROM sessions').get().n, 1);
  sql.prepare('DELETE FROM sessions WHERE token=?').run(first.token);
  assert.equal((await poll()).status, 'expired');
  assert.equal(sql.prepare('SELECT count(*) n FROM sessions').get().n, 0);

  const provider = await (await call('start', {provider:'qq'})).json();
  const qqToken = provider.qr.split('/').at(-1);
  const mismatched = await (await call('inspect', {scanToken:qqToken}, {id:2})).json();
  assert.equal(mismatched.provider, 'qq');
  assert.equal(mismatched.canApprove, false);
  assert.equal((await call('approve', {scanToken:qqToken}, {id:2})).status, 403);
  assert.equal((await call('approve', {scanToken:qqToken}, user)).status, 200);
  const approved = await (await call('poll', {deviceToken:provider.deviceToken})).json();
  assert.equal(sql.prepare('SELECT user_id FROM sessions WHERE token=?').get(approved.token).user_id, 1);

  const stale = await (await call('start')).json();
  sql.exec('UPDATE desktop_qr_logins SET expires_at=0');
  assert.equal((await call('approve', {scanToken:stale.qr.split('/').at(-1)}, user)).status, 410);
});
