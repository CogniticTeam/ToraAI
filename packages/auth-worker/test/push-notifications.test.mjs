import {test, after} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
import {registerHooks} from 'node:module';
const hooks = registerHooks({load(url, ctx, next) {
 if (url.endsWith('.sql')) return {format:'module', shortCircuit:true, source:`export default ${JSON.stringify(readFileSync(new URL(url), 'utf8'))}`};
 return next(url, ctx);
}});
after(() => hooks.deregister());
const {clearPushForSession, ensurePush, pushAccountMessage, pushRegistration, runScheduledPushes, savePushRegistration} = await import('../src/push-notifications.js');
const {CREDIT_SCALE, PLANS} = await import('../src/subscription-plans.js');

const START = Date.parse('2026-12-25T05:00:00Z');
const END = Date.parse('2027-01-01T05:00:00Z');
const DAY = 86400000;
const token = n => String(n).repeat(64).slice(0, 64);

function fixture() {
 const sql = new DatabaseSync(':memory:');
 sql.exec('CREATE TABLE users(id INTEGER PRIMARY KEY); INSERT INTO users VALUES(1),(2),(3),(4);');
 for (const file of ['0003_subscriptions.sql','0004_quota_resets.sql','0017_app_store_subscriptions.sql','0019_subscription_promotions.sql','0005_pro_two_windows.sql'])
  sql.exec(readFileSync(new URL('../migrations/' + file, import.meta.url), 'utf8'));
 const statement = (query, args = []) => {
  const q = () => sql.prepare(query);
  return {bind: (...values) => statement(query, values), run: () => ({meta:{changes:q().run(...args).changes}}), first: () => q().get(...args) || null, all: () => ({results:q().all(...args)})};
 };
 const db = {prepare: query => statement(query), async batch(items){sql.exec('BEGIN');try{const r=items.map(item=>item.run());sql.exec('COMMIT');return r;}catch(error){sql.exec('ROLLBACK');throw error;}}};
 return {sql, db};
}
function device(sql, userId, id, pushToken, environment = 'production', session = 'session-' + id) {
 sql.prepare('INSERT INTO mobile_devices(user_id,id,name,platform,token,push_environment,session_hash,updated_at) VALUES(?,?,?,?,?,?,?,0)')
  .run(userId, id, 'iPhone', 'ios', pushToken, pushToken ? environment : null, session);
}
function subscribe(sql, userId, planId) {
 const plan = PLANS.find(item => item.id === planId), limit = key => (plan.limits[key] || 0) * CREDIT_SCALE;
 sql.prepare('INSERT INTO user_subscription(user_id,plan_id,expires_at,five_hour_limit,week_limit,month_limit,updated_at) VALUES(?,?,?,?,?,?,0)')
  .run(userId, planId, END + 30 * DAY, limit('fiveHour'), limit('week'), limit('month'));
}
function apns(statusFor = () => 200) {
 const sent = [];
 return {sent, fetch: async (url, init) => {
  assert.equal(url, 'https://apns.internal/send');
  const {notifications} = JSON.parse(init.body);
  sent.push(...notifications);
  return Response.json({results: notifications.map(item => ({status: statusFor(item.token), reason: statusFor(item.token) === 400 ? 'BadDeviceToken' : null}))});
 }};
}

test('推送令牌：校验格式，同一令牌只属于一个账号，退出登录后清除', async () => {
 const {sql, db} = fixture();
 await ensurePush(db);
 assert.equal(pushRegistration({}), null);
 assert.deepEqual(pushRegistration({token: ''}), {clear: true});
 assert.deepEqual(pushRegistration({token: 'xyz', pushEnvironment: 'production'}), {invalid: true});
 assert.deepEqual(pushRegistration({token: token(1), pushEnvironment: 'staging'}), {invalid: true});
 assert.deepEqual(pushRegistration({token: token('A'), pushEnvironment: 'development'}), {token: token('a'), environment: 'development'});

 device(sql, 1, 'phone', null);
 device(sql, 2, 'phone', null);
 await savePushRegistration(db, 1, 'phone', {token: token(1), environment: 'production'});
 assert.equal(sql.prepare("SELECT token FROM mobile_devices WHERE user_id=1").get().token, token(1));
 await savePushRegistration(db, 2, 'phone', {token: token(1), environment: 'production'});
 assert.equal(sql.prepare("SELECT token FROM mobile_devices WHERE user_id=1").get().token, null, '换账号登录后旧账号不再收到推送');
 assert.equal(sql.prepare("SELECT push_environment FROM mobile_devices WHERE user_id=2").get().push_environment, 'production');

 await clearPushForSession(db, 'session-phone');
 assert.equal(sql.prepare("SELECT count(*) AS n FROM mobile_devices WHERE token IS NOT NULL").get().n, 0);
 sql.close();
});

test('节日推送：只发给正在享受活动 Pro 的用户，每条只发一次，无效令牌被清除', async () => {
 const {sql, db} = fixture();
 await ensurePush(db);
 subscribe(sql, 3, 'max5');
 subscribe(sql, 4, 'plus');
 device(sql, 1, 'a', token(1));
 device(sql, 2, 'b', token(2));
 device(sql, 3, 'c', token(3));
 device(sql, 4, 'd', token(4), 'development');
 device(sql, 4, 'e', null);
 const sender = apns(value => value === token(2) ? 410 : 200);
 const env = {DB: db, APNS: sender};

 assert.deepEqual(await runScheduledPushes({DB: db}, START), [], '未配置推送时不认领，等配置好再发');
 assert.deepEqual(await runScheduledPushes(env, START - 1), []);

 const [start] = await runScheduledPushes(env, START + 60000);
 assert.equal(start.id, 'holiday-2026-pro-start');
 assert.deepEqual(sender.sent.map(item => item.token).sort(), [token(1), token(2), token(4)], 'Max 付费用户不受活动影响，不推送');
 assert.equal(start.sent, 2);
 assert.equal(start.removed, 1);
 assert.equal(sql.prepare("SELECT token FROM mobile_devices WHERE id='b'").get().token, null);
 const first = sender.sent[0];
 assert.equal(first.payload.aps.alert['title-loc-key'], '节日 Pro 已开启');
 assert.equal(first.payload.link, undefined);
 assert.equal(sender.sent.find(item => item.token === token(4)).environment, 'development');

 assert.deepEqual(await runScheduledPushes(env, START + 120000), [], '不会重复推送');

 sender.sent.length = 0;
 const [ending] = await runScheduledPushes(env, END - DAY + 1000);
 assert.equal(ending.id, 'holiday-2026-pro-ending');
 assert.deepEqual(sender.sent.map(item => item.token).sort(), [token(1), token(4)]);
 assert.equal(sender.sent[0].payload.link, 'cognitic-tora://event/subscription');
 assert.equal(sender.sent[0].payload.aps.alert['loc-key'], '节日 Pro 权益将于 1 月 1 日 0:00（纽约时间）结束，订阅后可继续使用 Pro。');
 sql.close();
});

test('过期的定时推送不再补发', async () => {
 const {db} = fixture();
 const sender = apns();
 assert.deepEqual(await runScheduledPushes({DB: db, APNS: sender}, END), []);
 assert.equal(sender.sent.length, 0);
});

test('管理员消息可推送到单个账号或全部 iPhone', async () => {
 const {sql, db} = fixture();
 await ensurePush(db);
 device(sql, 1, 'a', token(1));
 device(sql, 2, 'b', token(2));
 sql.prepare("UPDATE mobile_devices SET platform='desktop' WHERE id='b'").run();
 device(sql, 3, 'c', token(3));
 const sender = apns();
 const one = await pushAccountMessage({DB: db, APNS: sender}, {target: 1, title: '标题', body: 'x'.repeat(1000)});
 assert.equal(one.sent, 1);
 assert.equal(sender.sent[0].payload.aps.alert.title, '标题');
 assert.equal(sender.sent[0].payload.aps.alert.body.length, 600);
 sender.sent.length = 0;
 await pushAccountMessage({DB: db, APNS: sender}, {target: null, title: 't', body: 'b'});
 assert.deepEqual(sender.sent.map(item => item.token).sort(), [token(1), token(3)], '只推送 iOS 设备');
 assert.equal((await pushAccountMessage({DB: db}, {target: null, title: 't', body: 'b'})).configured, false);
 sql.close();
});
