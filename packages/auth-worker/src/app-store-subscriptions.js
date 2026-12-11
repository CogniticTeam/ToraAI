import { Buffer } from 'node:buffer';
import plans from '../../../ios/Covey/Resources/CoveySubscriptionPlans.json' with { type: 'json' };
import { PLAN_RANKS } from '../../core/src/model-access.js';
import { appleStoreRoots, coveyStoreAppID, coveyStoreBundleID } from './apple-store-roots.js';
import { authError, authJSON, authLimit, readBoundedJSONBody } from './auth-security.js';
import { CREDIT_SCALE } from './subscription-plans.js';
import { publishAccountEvent } from './account-events.js';
import { readActiveSubscription } from './agent-credits.js';

const environments = ['Production', 'Sandbox'];
// App Store Server Notifications v2 status values.
const status = { active: 1, grace: 4, revoked: 5 };
const base = '/billing/app-store';
const productPlans = new Map(plans.flatMap(plan =>
  [plan.monthlyProductID, plan.yearlyProductID].filter(Boolean).map(id => [id, plan])
));
const allowedRelayOrigins = new Set(['https://api.cogniticteam.com', 'https://api.cogniticteam.com.cn']);
const transactionID = /^(0|[1-9][0-9]{0,31})$/;
const accountToken = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

class BillingError extends Error {
  constructor(code, detail, status = 400) {
    super(detail);
    this.code = code;
    this.status = status;
  }
}

const verifiers = new Map();
let appleSDK;
async function verifierFor(env, environment = env.APP_STORE_ENVIRONMENT || 'Production') {
  const appleID = Number(env.APP_STORE_APPLE_ID ?? coveyStoreAppID);
  if (!environments.includes(environment) ||
      (environment === 'Production' && (!Number.isSafeInteger(appleID) || appleID <= 0))) {
    throw new BillingError('app_store_unavailable', 'App Store 订阅服务暂未启用。', 503);
  }
  if (env.APP_STORE_VERIFY) {
    const verify = async (kind, signed) => {
      const response = await env.APP_STORE_VERIFY.fetch('https://app-store.internal/verify', {
        method: 'POST', headers: {'content-type':'application/json'},
        body: JSON.stringify({kind, environment, signed}),
      });
      if (response.ok) return response.json();
      if (response.status === 400) {
        const error = await response.json();
        throw new BillingError(error.code === 'app_store_environment_mismatch' ? error.code : 'invalid_store_signature',
                               '无法验证此 Apple 订阅交易。', 400);
      }
      throw new BillingError('app_store_retry', 'Apple 订阅暂时无法同步，请稍后重试。', 503);
    };
    return {
      verifyAndDecodeTransaction: signed => verify('transaction', signed),
      verifyAndDecodeNotification: signed => verify('notification', signed),
      verifyAndDecodeRenewalInfo: signed => verify('renewal', signed),
    };
  }
  const key = environment + ':' + (appleID || '');
  if (!verifiers.has(key)) {
    // The SDK initializes its OCSP crypto library when imported. Workers permits that only in a request.
    appleSDK = await import('@apple/app-store-server-library');
    verifiers.set(key, new appleSDK.SignedDataVerifier(
        appleStoreRoots.map(cert => Buffer.from(cert, 'base64')),
        true, environment, coveyStoreBundleID,
        Number.isSafeInteger(appleID) && appleID > 0 ? appleID : undefined,
      ));
  }
  return verifiers.get(key);
}

// Sandbox server notifications carry data.environment = "Sandbox" and need the Sandbox verifier.
function notificationEnvironment(signed, configured) {
  if (configured !== 'Production') return configured;
  try {
    const claims = JSON.parse(Buffer.from(signed.split('.')[1], 'base64url').toString('utf8'));
    if (claims?.data?.environment === 'Sandbox') return 'Sandbox';
  } catch {}
  return configured;
}

function clientVerificationEnvironment(signed, configured) {
  if (configured !== 'Production') return configured;
  // The unsigned claim only selects a verifier. No account data changes until Apple signature and ownership checks pass.
  try {
    const claims = JSON.parse(Buffer.from(signed.split('.')[1], 'base64url').toString('utf8'));
    if (claims.environment === 'Sandbox') return 'Sandbox';
  } catch { /* The default verifier will reject an invalid payload. */ }
  return configured;
}

async function signedBody(request, field) {
  let body;
  try {
    body = await readBoundedJSONBody(request, 128 * 1024);
  } catch (error) {
    const tooLarge = error.message === 'body_too_large';
    throw new BillingError('invalid_store_payload', 'App Store 请求格式无效。', tooLarge ? 413 : 400);
  }
  const signed = body[field];
  if (typeof signed !== 'string' || !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(signed)) {
    throw new BillingError('invalid_store_payload', 'App Store 签名数据无效。');
  }
  return signed;
}

const timestamp = value => Number.isSafeInteger(value) && value > 0 && value < 8640000000000000;

function validateTransaction(transaction) {
  const plan = productPlans.get(transaction.productId);
  if (!plan || transaction.type !== 'Auto-Renewable Subscription') return null;
  if (!transactionID.test(transaction.transactionId || '') || !transactionID.test(transaction.originalTransactionId || '') ||
      !environments.includes(transaction.environment) ||
      !timestamp(transaction.purchaseDate) || !timestamp(transaction.expiresDate) || !timestamp(transaction.signedDate) ||
      (transaction.revocationDate != null && !timestamp(transaction.revocationDate))) {
    throw new BillingError('invalid_store_transaction', 'Apple 交易信息不完整。');
  }
  return plan;
}

function notOwned() {
  return new BillingError('app_store_account_mismatch', '请使用购买时登录的 Covey 账号恢复订阅。', 409);
}

async function getOrCreateAccountToken(db, userID) {
  await db.prepare('INSERT INTO app_store_accounts(user_id, account_token) VALUES (?, ?) ON CONFLICT(user_id) DO NOTHING')
    .bind(userID, crypto.randomUUID().toLowerCase()).run();
  const row = await db.prepare('SELECT account_token FROM app_store_accounts WHERE user_id = ?').bind(userID).first();
  return row.account_token;
}

async function transactionOwner(db, transaction, requestedUserID) {
  const {environment, originalTransactionId, appAccountToken} = transaction;
  const link = await db.prepare(
    'SELECT user_id FROM app_store_subscription_links WHERE environment = ? AND original_transaction_id = ?'
  ).bind(environment, originalTransactionId).first();

  const token = typeof appAccountToken === 'string' ? appAccountToken.toLowerCase() : '';
  const tokenOwner = accountToken.test(token)
    ? await db.prepare('SELECT user_id FROM app_store_accounts WHERE account_token = ?').bind(token).first()
    : null;
  const userID = link?.user_id ?? tokenOwner?.user_id;
  if (!userID || (token && tokenOwner?.user_id !== userID) || (requestedUserID && requestedUserID !== userID)) {
    if (requestedUserID) throw notOwned();
    return;
  }
  return userID;
}

async function saveTransaction(db, transaction, plan, requestedUserID, notification = null) {
  const {
    environment, originalTransactionId, transactionId, productId, purchaseDate,
    expiresDate, signedDate, revocationDate, isUpgraded,
  } = transaction;
  const userID = await transactionOwner(db, transaction, requestedUserID);
  if (!userID) return;
  // Bind the chain and admit a receipt only if this account owns it at commit time.
  const updates = [
    db.prepare(`
      INSERT INTO app_store_subscription_links(environment, original_transaction_id, user_id)
      VALUES (?, ?, ?) ON CONFLICT DO NOTHING
    `).bind(environment, originalTransactionId, userID),
    db.prepare(`
      INSERT INTO app_store_subscription_transactions(
        environment, transaction_id, original_transaction_id, product_id, plan_id, plan_rank,
        five_hour_limit, week_limit, purchased_at, expires_at, signed_at, revoked_at, is_upgraded
      )
      SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
      WHERE EXISTS (
        SELECT 1 FROM app_store_subscription_links
        WHERE environment = ? AND original_transaction_id = ? AND user_id = ?
      )
      ON CONFLICT(environment, transaction_id) DO UPDATE SET
        expires_at = excluded.expires_at,
        signed_at = excluded.signed_at,
        revoked_at = CASE WHEN excluded.signed_at > signed_at THEN excluded.revoked_at
                          ELSE MAX(revoked_at, excluded.revoked_at) END,
        is_upgraded = MAX(is_upgraded, excluded.is_upgraded)
      WHERE original_transaction_id = excluded.original_transaction_id AND excluded.signed_at >= signed_at
    `).bind(
      environment, transactionId, originalTransactionId, productId, plan.id, PLAN_RANKS[plan.id],
      (plan.workLimits?.fiveHour ?? 0) * CREDIT_SCALE, (plan.workLimits?.week ?? 0) * CREDIT_SCALE,
      purchaseDate, expiresDate, signedDate, revocationDate ?? 0, isUpgraded ? 1 : 0,
      environment, originalTransactionId, userID,
    ),
  ];

  if (notification) {
    updates.push(db.prepare(`
      UPDATE app_store_subscription_transactions SET
        notification_signed_at = ?, notification_status = ?, grace_expires_at = ?,
        refund_reversed_at = MAX(refund_reversed_at, ?)
      WHERE environment = ? AND transaction_id = ? AND original_transaction_id = ? AND notification_signed_at < ?
        AND EXISTS (
          SELECT 1 FROM app_store_subscription_links
          WHERE environment = ? AND original_transaction_id = ? AND user_id = ?
        )
    `).bind(
      notification.signedDate, notification.status, notification.graceExpiresAt,
      notification.refundReversedAt, environment, transactionId, originalTransactionId,
      notification.signedDate, environment, originalTransactionId, userID,
    ));
  }

  // Includes stale and repeated deliveries because an already accepted receipt is a valid acknowledgement.
  updates.push(db.prepare(`
    SELECT 1 FROM app_store_subscription_transactions AS transactions
    JOIN app_store_subscription_links AS links USING (environment, original_transaction_id)
    WHERE transactions.environment = ? AND transaction_id = ? AND original_transaction_id = ? AND links.user_id = ?
  `).bind(environment, transactionId, originalTransactionId, userID));
  const results = await db.batch(updates);
  const accepted = results.at(-1)?.results?.length;
  if (!accepted && requestedUserID) throw notOwned();
  return accepted ? userID : null;
}

function publishSubscriptionChange(env, ctx, userID) {
  if (!userID || !ctx || !env.ACCOUNT_EVENTS) return;
  ctx.waitUntil(publishAccountEvent(env, userID, { type: 'subscription-changed' })
    .catch(() => { /* The next account refresh reads the committed entitlement. */ }));
}

async function storeNotification(verifier, notification, transaction) {
  if (!timestamp(notification.signedDate)) throw new BillingError('invalid_store_notification', 'Apple 通知缺少签名时间。');
  const refunded = ['REFUND', 'REVOKE'].includes(notification.notificationType);
  const reversed = notification.notificationType === 'REFUND_REVERSED';
  const currentStatus = refunded ? status.revoked : (notification.data.status ?? (reversed ? status.active : 0));
  let graceExpiresAt = 0;
  if (currentStatus === status.grace && notification.data.signedRenewalInfo) {
    const renewal = await verifier.verifyAndDecodeRenewalInfo(notification.data.signedRenewalInfo);
    if (renewal.originalTransactionId !== transaction.originalTransactionId) {
      throw new BillingError('invalid_store_notification', 'Apple 续费信息与交易不匹配。');
    }
    if (timestamp(renewal.gracePeriodExpiresDate)) graceExpiresAt = renewal.gracePeriodExpiresDate;
  }
  return { signedDate: notification.signedDate, status: currentStatus, graceExpiresAt, refundReversedAt: reversed ? notification.signedDate : 0 };
}

async function relayNotification(env, request, signedPayload) {
  const origin = env.APP_STORE_NOTIFICATION_RELAY_ORIGIN?.replace(/\/$/, '');
  if (!origin || origin === new URL(request.url).origin) return;
  if (!allowedRelayOrigins.has(origin)) {
    throw new BillingError('app_store_relay_unavailable', '订阅通知转发地址配置无效。', 503);
  }
  try {
    const response = await fetch(origin + base + '/notifications/relay', {
      method: 'POST', redirect: 'manual', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ signedPayload }), signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) throw Error('notification relay failed');
  } catch {
    throw new BillingError('app_store_relay_unavailable', '订阅通知暂未同步到另一服务区。', 503);
  }
}

export async function handleAppStoreSubscriptions(request, env, user, { createVerifier = verifierFor, ctx } = {}) {
  const path = new URL(request.url).pathname.replace(/\/+$/, '');
  const isNotification = path === base + '/notifications' || path === base + '/notifications/relay';
  if (!isNotification && ![base + '/account-token', base + '/transactions'].includes(path)) {
    return authError('not_found', '订阅接口不存在。', 404);
  }
  if (request.method !== 'POST') return authError('method_not_allowed', '请求方式无效。', 405);
  if (!isNotification && !user) return authError('auth_required', '请先登录 Covey。', 401);
  if (user?.banned) return authError('account_banned', '此账户无法开通订阅。', 403);
  let stage = 'setup';

  try {
    if (path === base + '/account-token') {
      await createVerifier(env);
      const appAccountToken = await getOrCreateAccountToken(env.DB, user.id);
      return authJSON({ appAccountToken, subscription: await readActiveSubscription(env.DB, user.id) });
    }
    if (isNotification) {
      const signedPayload = await signedBody(request, 'signedPayload');
      const verifier = await createVerifier(env, notificationEnvironment(signedPayload, env.APP_STORE_ENVIRONMENT || 'Production'));
      const notification = await verifier.verifyAndDecodeNotification(signedPayload);
      if (notification.data?.signedTransactionInfo) {
        const transaction = await verifier.verifyAndDecodeTransaction(notification.data.signedTransactionInfo);
        const plan = validateTransaction(transaction);
        if (plan) {
          const state = await storeNotification(verifier, notification, transaction);
          const userID = await saveTransaction(env.DB, transaction, plan, null, state);
          publishSubscriptionChange(env, ctx, userID);
        }
      }
      if (path === base + '/notifications') await relayNotification(env, request, signedPayload);
      return authJSON({ ok: true });
    }

    if (!await authLimit(env.DB, 'app-store-transaction:' + user.id, 60)) {
      return authError('rate_limited', '订阅同步过于频繁，请稍后重试。', 429);
    }
    const signed = await signedBody(request, 'signedTransaction');
    stage = 'verification';
    const configured = env.APP_STORE_ENVIRONMENT || 'Production';
    const environment = clientVerificationEnvironment(signed, configured);
    const verifier = await createVerifier(env, environment);
    const transaction = await verifier.verifyAndDecodeTransaction(signed);
    if (transaction.environment !== environment) {
      return authError('app_store_environment_mismatch', '无法验证此 Apple 订阅交易。', 400);
    }
    const plan = validateTransaction(transaction);
    if (!plan) return authError('unknown_store_product', '这笔 Apple 交易不属于 Covey 订阅。', 422);
    // Sandbox purchases (App Review, TestFlight) are granted like production ones. They stay apart
    // by environment and expire on Apple's accelerated sandbox schedule.
    if (environment === 'Sandbox') console.info('[app-store] Sandbox purchase granted');
    stage = 'entitlement';
    await saveTransaction(env.DB, transaction, plan, user.id);
    publishSubscriptionChange(env, ctx, user.id);
    console.info('[app-store] Subscription synchronized');
    return authJSON({ ok: true, subscription: await readActiveSubscription(env.DB, user.id) });
  } catch (error) {
    if (error instanceof BillingError) return authError(error.code, error.message, error.status);
    if (appleSDK && error instanceof appleSDK.VerificationException &&
        error.status !== appleSDK.VerificationStatus.RETRYABLE_VERIFICATION_FAILURE) {
      const code = error.status === appleSDK.VerificationStatus.INVALID_ENVIRONMENT
        ? 'app_store_environment_mismatch' : 'invalid_store_signature';
      if (!isNotification) console.warn('[app-store] Receipt verification rejected', code);
      return authError(code, '无法验证此 Apple 订阅交易。', 400);
    }
    if (!isNotification) console.warn('[app-store] Receipt synchronization unavailable', stage);
    return authError('app_store_retry', 'Apple 订阅暂时无法同步，请稍后重试。', 503);
  }
}
