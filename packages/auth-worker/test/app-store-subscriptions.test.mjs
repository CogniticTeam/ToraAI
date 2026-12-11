import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { Environment, Status, Type } from '@apple/app-store-server-library';

import { readAgentQuota, reserveCreditStatement, settleCredit } from '../src/agent-credits.js';
import { handleAppStoreSubscriptions } from '../src/app-store-subscriptions.js';
import { handleUserQuota } from '../src/quota-management.js';

const day = 86400000;
const start = Date.now();
const prefix = 'com.cogniticteam.tora.subscription.';
const endpoint = 'https://fixture.invalid/billing/app-store/';
const user = { id: 1 };
const secondUser = { id: 2 };

function setup(t) {
  const sql = new DatabaseSync(':memory:');
  t.after(() => sql.close());
  sql.exec(`
    CREATE TABLE users(id INTEGER PRIMARY KEY);
    INSERT INTO users VALUES (1), (2);
    CREATE TABLE auth_flow_limits(id TEXT PRIMARY KEY, window INTEGER NOT NULL, total INTEGER NOT NULL);
  `);
  for (const file of ['0003_subscriptions.sql','0004_quota_resets.sql','0017_app_store_subscriptions.sql','0019_subscription_promotions.sql']) {
    sql.exec(readFileSync(new URL('../migrations/' + file, import.meta.url), 'utf8'));
  }
  const DB = {
    prepare(statement) {
      return { bind(...params) {
        return {
          statement, params,
          first: () => sql.prepare(statement).get(...params),
          run: () => ({ meta: { changes: sql.prepare(statement).run(...params).changes } }),
          all: () => ({ results: sql.prepare(statement).all(...params) }),
        };
      } };
    },
    batch(statements) {
      sql.exec('BEGIN');
      try {
        const results = statements.map(({statement,params}) => ({results: sql.prepare(statement).all(...params)}));
        sql.exec('COMMIT');
        return results;
      } catch (error) {
        sql.exec('ROLLBACK');
        throw error;
      }
    },
  };
  const signed = new Map();
  const verifier = {
    verifyAndDecodeTransaction: id => signed.get(id),
    verifyAndDecodeRenewalInfo: id => signed.get(id),
    verifyAndDecodeNotification: id => signed.get(id),
  };
  function seal(decoded) {
    const claims = Buffer.from(JSON.stringify({environment:decoded.environment, fixture:signed.size})).toString('base64url');
    const signedValue = 'header.' + claims + '.signature';
    signed.set(signedValue, decoded);
    return signedValue;
  }
  const env = {DB, APP_STORE_ENVIRONMENT: Environment.SANDBOX};
  const call = (path, body, actor = user, verify = true) => handleAppStoreSubscriptions(
    new Request(endpoint + path, {method: 'POST', body: body ? JSON.stringify(body) : undefined}),
    env, actor, verify ? {createVerifier: () => verifier} : undefined,
  );
  const transaction = (suffix, fields = {}) => ({
    type: Type.AUTO_RENEWABLE_SUBSCRIPTION, bundleId: 'com.cogniticteam.tora', environment: Environment.SANDBOX,
    originalTransactionId: '1111', transactionId: '1001', productId: prefix + suffix,
    purchaseDate: start - 3000, expiresDate: start + 30 * day, signedDate: start,
    ...fields,
  });
  const submit = (receipt, actor = user) => call('transactions', {signedTransaction: seal(receipt)}, actor);
  const notify = (receipt, changes = {}) => {
    const { notificationType = 'DID_RENEW', status = Status.ACTIVE, signedDate = start + 1000, renewal } = changes;
    return call('notifications', {signedPayload: seal({
      notificationType, signedDate, data: {
        status, signedTransactionInfo: seal(receipt), ...(renewal ? {signedRenewalInfo: seal(renewal)} : {}),
      },
    })}, null);
  };
  const getToken = async (actor = user) => {
    const response = await call('account-token', null, actor);
    assert.equal(response.status, 200);
    return (await response.json()).appAccountToken;
  };

  return { DB, sql, env, call, getToken, transaction, submit, notify };
}

test('all six products bind to one Covey account and use the configured 5-hour or weekly allowances', async t => {
  const f = setup(t);
  assert.equal((await f.call('account-token', null, null)).status, 401);
  const token = await f.getToken();
  assert.match(token, /^[a-f0-9-]{36}$/);
  assert.equal(await f.getToken(), token);
  const otherToken = await f.getToken(secondUser);
  assert.notEqual(otherToken, token);
  const expectations = [
    ['chatplus.monthly', 'plus', []],
    ['chatplus.yearly', 'plus', []],
    ['pro.monthly', 'pro', [['fiveHour', 200], ['week', 900]]],
    ['max.monthly', 'max5', [['week', 5500]]],
    ['maxplus.monthly', 'max20', [['week', 12000]]],
    ['ultra.monthly', 'ultra', [['week', 32000]]],
  ];
  for (const [i, [product, planId, windows]] of expectations.entries()) {
    const receipt = f.transaction(product, {
      appAccountToken: token, transactionId: String(1001 + i), purchaseDate: start - 3000 + i,
      expiresDate: start + (product.endsWith('yearly') ? 365 : 30) * day,
    });
    assert.equal((await f.submit(receipt, secondUser)).status, 409);
    const confirmed = await f.submit(receipt);
    assert.equal(confirmed.status, 200);
    const acknowledgment = await confirmed.json();
    assert.equal(acknowledgment.subscription.planId, planId);
    assert.equal(acknowledgment.subscription.source, 'app-store');
    assert.equal((await f.submit(receipt)).status, 200);
    const quota = await readAgentQuota(f.DB, user.id);
    assert.equal(quota.subscription.planId, planId);
    assert.equal(quota.subscription.source, 'app-store');
    assert.deepEqual(quota.windows.map(window => [window.key, window.limitMicro / 1000000]), windows);
  }
  assert.equal(f.sql.prepare('SELECT COUNT(*) AS count FROM app_store_subscription_transactions').get().count, 6);
  assert.equal((await readAgentQuota(f.DB, secondUser.id)).subscription, null);
  assert.equal((await f.submit(f.transaction('max.monthly', {appAccountToken: otherToken, transactionId:'1017'}), secondUser)).status, 409);
  assert.equal((await f.submit(f.transaction('pro.monthly', {originalTransactionId:'99',transactionId:'1020'}))).status, 409);
});

test('the quota endpoint and atomic reservations share the Apple entitlement across work modes', async t => {
  const f = setup(t);
  const token = await f.getToken();
  await f.submit(f.transaction('pro.monthly', {appAccountToken: token}));
  const reserve = (requestId, feature, credits, now = start) => f.DB.batch([
    reserveCreditStatement(f.DB,{userId:user.id,requestId,model:'deepseek-flash',feature,reserved:credits * 1000000,now}),
  ]);
  await reserve('web-turn', 'tochat-work', 180);
  await settleCredit(f.DB,{userId:user.id,requestId:'web-turn',model:'deepseek-flash',unknown:true});
  assert.throws(() => reserve('desktop-too-large', 'tocode', 21), /AGENT_CREDIT_LIMIT/);
  await reserve('desktop-turn', 'tocode', 20);
  const response = await handleUserQuota(new Request('https://fixture.invalid/quota/overview'),f.env,user);
  const quota = await response.json();
  assert.equal(quota.workAllowed,true);
  assert.deepEqual(quota.windows.map(window => [window.key, window.availableCredits]), [['fiveHour',0],['week',700]]);
  assert.throws(() => reserve('over-week', 'tocode', 701, start + 5*3600000 + 1), /AGENT_CREDIT_LIMIT/);
  await reserve('released', 'tocode', 200, start + 5*3600000 + 1);
});

test('renewals, late refunds, signed grace periods and refund reversals apply in Apple transaction order', async t => {
  const f = setup(t);
  const token = await f.getToken();
  const first = f.transaction('pro.monthly', {appAccountToken:token, expiresDate:start + day});
  assert.equal((await f.notify(first,{notificationType:'SUBSCRIBED'})).status,200);

  const renewal = f.transaction('max.monthly',{
    originalTransactionId:first.originalTransactionId,transactionId:'1002',purchaseDate:start + day,
    expiresDate:start + 31*day,signedDate:start + day,
  });
  assert.equal((await f.notify(renewal,{signedDate:start + day})).status,200);
  assert.equal((await f.notify({...first,revocationDate:start + 2*day,signedDate:start + 2*day},{
    notificationType:'REFUND',signedDate:start + 2*day,
  })).status,200);
  assert.equal((await readAgentQuota(f.DB,user.id,start + 3*day)).subscription.planId,'max5');

  const grace = {
    notificationType:'DID_FAIL_TO_RENEW',status:Status.BILLING_GRACE_PERIOD,signedDate:start + 31*day,
    renewal:{originalTransactionId:renewal.originalTransactionId,gracePeriodExpiresDate:start + 34*day},
  };
  assert.equal((await f.notify(renewal,grace)).status,200);
  assert.equal((await f.submit(renewal)).status,200);
  assert.equal((await readAgentQuota(f.DB,user.id,start + 32*day)).subscription.planId,'max5');

  const refunded = {...renewal,revocationDate:start + 12*day,signedDate:start + 12*day};
  assert.equal((await f.notify(refunded,{notificationType:'REFUND',signedDate:start + 32*day})).status,200);
  // A duplicate StoreKit receipt can't restore an entitlement revoked by a newer signed notification.
  assert.equal((await f.submit(renewal)).status,200);
  assert.equal((await readAgentQuota(f.DB,user.id,start + 32*day)).subscription,null);
  assert.equal((await f.notify(renewal,{notificationType:'REFUND_REVERSED',signedDate:start + 33*day})).status,200);
  assert.equal((await readAgentQuota(f.DB,user.id,start + 13*day)).subscription.planId,'max5');
  assert.equal((await f.notify(renewal,grace)).status,200);
  assert.equal((await readAgentQuota(f.DB,user.id,start + 35*day)).subscription,null);
});

test('an expired App Store upgrade falls back to an independent legacy grant', async t => {
  const f = setup(t);
  f.sql.prepare('INSERT INTO user_subscription VALUES (?, ?, ?, ?, ?, ?, ?)')
    .run(user.id,'pro',start + 40*day,1000000000,3200000000,0,start);
  await f.submit(f.transaction('max.monthly',{appAccountToken:await f.getToken(),expiresDate:start + day}));
  assert.equal((await readAgentQuota(f.DB,user.id,start)).subscription.planId,'max5');
  const later = await readAgentQuota(f.DB,user.id,start + 2*day);
  assert.equal(later.subscription.planId,'pro');
  assert.equal(later.subscription.source,'legacy');
});

test('production can bind the Covey account without an Apple ID override and rejects forged data', async t => {
  const f = setup(t);
  f.env.APP_STORE_ENVIRONMENT = Environment.PRODUCTION;
  const binding = await f.call('account-token', null, user, false);
  assert.equal(binding.status, 200);
  assert.match((await binding.json()).appAccountToken, /^[a-f0-9-]{36}$/);
  const forged = 'eyJhbGciOiJFUzI1NiJ9.e30.abcd';
  const notice = await f.call('notifications',{signedPayload: forged},null,false);
  assert.equal(notice.status,400);
  assert.equal((await notice.json()).code,'invalid_store_signature');
  assert.equal(f.sql.prepare('SELECT COUNT(*) AS count FROM app_store_subscription_transactions').get().count,0);
});

test('an invalid explicit production Apple ID fails before purchase', async t => {
  const f = setup(t);
  f.env.APP_STORE_ENVIRONMENT = Environment.PRODUCTION;
  f.env.APP_STORE_APPLE_ID = 'invalid';
  const binding = await f.call('account-token', null, user, false);
  assert.equal(binding.status, 503);
  assert.equal((await binding.json()).code, 'app_store_unavailable');
});

test('a verified Sandbox receipt is granted on Production, kept apart from production purchases', async t => {
  const f = setup(t);
  f.env.APP_STORE_ENVIRONMENT = Environment.PRODUCTION;
  const token = await f.getToken();
  const sandbox = f.transaction('pro.monthly', {appAccountToken:token});
  assert.equal((await f.submit(sandbox, secondUser)).status, 409);
  const confirmed = await f.submit(sandbox);
  assert.equal(confirmed.status, 200);
  const body = await confirmed.json();
  assert.equal(body.sandboxPlan, undefined);
  assert.equal(body.subscription.planId, 'pro');
  assert.equal((await readAgentQuota(f.DB, user.id)).subscription.source, 'app-store');

  const charged = {...sandbox, environment:Environment.PRODUCTION};
  const synced = await f.submit(charged);
  assert.equal(synced.status, 200);
  assert.equal((await synced.json()).subscription.planId, 'pro');
  assert.equal(f.sql.prepare('SELECT count(*) n FROM app_store_subscription_transactions').get().n, 2);
  assert.deepEqual(f.sql.prepare('SELECT environment FROM app_store_subscription_transactions ORDER BY environment').all().map(r => r.environment), ['Production', 'Sandbox']);
});
