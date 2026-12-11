import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
import {readAgentQuota,reserveCreditStatement,settleCredit} from '../src/agent-credits.js';
import {hasOfficialWorkSubscription} from '../src/model-access.js';
import {handleSubscriptions} from '../src/subscriptions.js';
import {CREDIT_SCALE,PLANS} from '../src/subscription-plans.js';

// 2026-12-25 00:00 and 2027-01-01 00:00 in New York (EST, UTC-5).
const START = Date.parse('2026-12-25T05:00:00Z');
const END = Date.parse('2027-01-01T05:00:00Z');
const DAY = 86400000;

function fixture() {
 const sql = new DatabaseSync(':memory:');
 sql.exec('CREATE TABLE users(id INTEGER PRIMARY KEY); INSERT INTO users VALUES(1),(2),(3),(4);');
 for (const file of ['0003_subscriptions.sql','0004_quota_resets.sql','0017_app_store_subscriptions.sql','0019_subscription_promotions.sql','0005_pro_two_windows.sql'])
  sql.exec(readFileSync(new URL('../migrations/' + file, import.meta.url), 'utf8'));
 const db = {prepare(query){const q=sql.prepare(query);return{bind(...args){return{run:()=>({meta:{changes:q.run(...args).changes}}),first:()=>q.get(...args)||null,all:()=>({results:q.all(...args)})};}};},async batch(items){sql.exec('BEGIN');try{const r=items.map(item=>item.run());sql.exec('COMMIT');return r;}catch(error){sql.exec('ROLLBACK');throw error;}}};
 return {sql, db};
}
function subscribe(sql, userId, planId, expiresAt) {
 const plan = PLANS.find(item => item.id === planId), limit = key => (plan.limits[key] || 0) * CREDIT_SCALE;
 sql.prepare('INSERT INTO user_subscription(user_id,plan_id,expires_at,five_hour_limit,week_limit,month_limit,updated_at) VALUES(?,?,?,?,?,?,?)')
  .run(userId, planId, expiresAt, limit('fiveHour'), limit('week'), limit('month'), 0);
}
const reserve = (db, userId, requestId, now, credits = 1) =>
 db.batch([reserveCreditStatement(db, {userId, requestId, model:'gpt-6.1-sol', feature:'tocode', reserved:credits * CREDIT_SCALE, now})]);

test('节日 Pro 只在纽约时间 12/25 00:00 至 1/1 00:00 对所有用户生效', async () => {
 const {sql, db} = fixture();
 assert.equal(START, 1798174800000);
 assert.equal(END, 1798779600000);
 const row = sql.prepare("SELECT * FROM subscription_promotions WHERE id='holiday-2026-pro'").get();
 assert.equal(row.starts_at, START);
 assert.equal(row.ends_at, END);
 const pro = PLANS.find(plan => plan.id === 'pro');
 assert.equal(row.five_hour_limit, pro.limits.fiveHour * CREDIT_SCALE);
 assert.equal(row.week_limit, pro.limits.week * CREDIT_SCALE);
 assert.equal(row.month_limit, 0);

 assert.equal((await readAgentQuota(db, 1, START - 1)).subscription, null);
 await assert.rejects(reserve(db, 1, 'early', START - 1), /SUBSCRIPTION_REQUIRED/);

 for (const now of [START, END - 1]) {
  const quota = await readAgentQuota(db, 1, now);
  assert.equal(quota.subscription.planId, 'pro');
  assert.equal(quota.subscription.source, 'promotion');
  assert.equal(quota.subscription.promotionId, 'holiday-2026-pro');
  assert.equal(quota.subscription.expiresAt, '2027-01-01T05:00:00.000Z');
  assert.deepEqual(quota.windows.map(window => window.key), ['fiveHour', 'week']);
  assert.ok(hasOfficialWorkSubscription(quota.subscription));
 }
 await reserve(db, 1, 'during', START + 1000);
 assert.equal(sql.prepare("SELECT promotion_id FROM promotion_usage WHERE user_id=1 AND request_id='during'").get().promotion_id, 'holiday-2026-pro');

 assert.equal((await readAgentQuota(db, 1, END)).subscription, null);
 await assert.rejects(reserve(db, 1, 'late', END), /SUBSCRIPTION_REQUIRED/);

 sql.exec('INSERT INTO users VALUES(9)');
 assert.equal((await readAgentQuota(db, 9, START + DAY)).subscription.planId, 'pro', '活动期间新注册的用户同样可用');
 sql.close();
});

test('活动 Pro 沿用 Pro 窗口上限，超出后拒绝', async () => {
 const {db, sql} = fixture();
 const pro = PLANS.find(plan => plan.id === 'pro');
 await reserve(db, 1, 'five-hour-full', START + 1000, pro.limits.fiveHour);
 await assert.rejects(reserve(db, 1, 'over', START + 2000), /CREDIT_LIMIT/);
 assert.equal((await readAgentQuota(db, 1, START + 3000)).canUseAgent, false);
 sql.close();
});

test('更高档或同档付费订阅保持原样；Plus 在活动期间升为 Pro，活动用量不占用 Plus 额度', async () => {
 const {sql, db} = fixture();
 subscribe(sql, 2, 'max5', END + 30 * DAY);
 subscribe(sql, 3, 'pro', END + 30 * DAY);
 subscribe(sql, 4, 'plus', END + 30 * DAY);
 const during = START + DAY;

 const max = await readAgentQuota(db, 2, during);
 assert.equal(max.subscription.planId, 'max5');
 assert.equal(max.subscription.source, 'legacy');
 const paidPro = await readAgentQuota(db, 3, during);
 assert.equal(paidPro.subscription.source, 'legacy');
 assert.equal(paidPro.subscription.planId, 'pro');

 const plus = await readAgentQuota(db, 4, during);
 assert.equal(plus.subscription.planId, 'pro');
 assert.equal(plus.subscription.source, 'promotion');

 const plusPlan = PLANS.find(plan => plan.id === 'plus');
 // More than a whole Plus week in the last hours, allowed by the promotional Pro windows.
 for (const [requestId, at] of [['holiday-a', END - 11 * 3600000], ['holiday-b', END - 5 * 3600000]]) {
  await reserve(db, 4, requestId, at, plusPlan.limits.week / 2 + 100);
  await settleCredit(db, {userId:4, requestId, model:'gpt-6.1-sol', unknown:true});
 }
 await reserve(db, 3, 'paid-pro-work', during, 10);
 await settleCredit(db, {userId:3, requestId:'paid-pro-work', model:'gpt-6.1-sol', unknown:true});
 await reserve(db, 2, 'max-work', during, 10);
 assert.deepEqual(sql.prepare('SELECT DISTINCT user_id FROM promotion_usage ORDER BY user_id').all().map(row => row.user_id), [4]);

 const after = await readAgentQuota(db, 4, END + 1000);
 assert.equal(after.subscription.planId, 'plus');
 assert.equal(after.remainingPercent, 100);
 await reserve(db, 4, 'after-holiday', END + 2000, 10);
 assert.equal((await readAgentQuota(db, 3, END + 1000)).remainingPercent < 100, true, '付费用户自己的用量照常计算');
 sql.close();
});

test('活动 Pro 不阻止免费用户下单 Plus', async (t) => {
 const {sql, db} = fixture();
 t.mock.timers.enable({apis:['Date'], now:START + DAY});
 const response = await handleSubscriptions(
  new Request('https://test/billing/checkout', {method:'POST', body:JSON.stringify({planId:'plus'})}),
  {DB:db}, null, {id:1});
 assert.equal(response.status, 200);
 sql.close();
});
