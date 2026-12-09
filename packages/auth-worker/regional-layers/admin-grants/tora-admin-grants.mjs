// Admin grants layer for the live regional bundle: reset cards, quota resets and plan activation
// for a chosen audience. Routed from index.js under /admin/grants/ after the existing admin check.
import schemaSql from "./tora-admin-grants-schema.sql";
import viewSql from "./tora-admin-grants-view.sql";

const DAY = 864e5;
const CREDIT_SCALE = 1e6;
const BUSY_WINDOW = 3e5;
const MAX_RANGE = 400 * DAY;

// App Store work limits (ios/Tora/Resources/ToraSubscriptionPlans.json). Chat+ has no work pool.
export const GRANT_PLANS = Object.freeze([
  { id: "plus", name: "Chat+", rank: 1, limits: {} },
  { id: "pro", name: "Pro", rank: 2, limits: { fiveHour: 200, week: 900 } },
  { id: "max5", name: "Max", rank: 3, limits: { week: 5500 } },
  { id: "max20", name: "Max+", rank: 4, limits: { week: 12000 } },
  { id: "ultra", name: "Ultra", rank: 5, limits: { week: 32000 } },
]);
// Plans a user can currently hold from any source (Afdian also sells Ultra x).
const HELD_PLANS = Object.freeze([
  { id: "plus", name: "Plus / Chat+" }, { id: "pro", name: "Pro" }, { id: "max5", name: "Max 5x / Max" },
  { id: "max20", name: "Max 20x / Max+" }, { id: "ultra", name: "Ultra" }, { id: "ultrax", name: "Ultra x" },
]);
const AUDIENCES = new Set(["all", "users", "login", "subscribed", "unsubscribed", "affected", "plan"]);
const ACTIONS = new Set(["cards", "reset", "plan"]);

const statements = sql => sql.trim().split(/\n\n+/);
const ready = new WeakMap();
export function ensureAdminGrantsSchema(db) {
  if (!ready.has(db)) ready.set(db, (async () => {
    await db.batch(statements(schemaSql).map(statement => db.prepare(statement)));
    const view = await db.prepare("SELECT sql FROM sqlite_master WHERE type='view' AND name='account_subscription_entitlements'").first();
    if (!String(view?.sql || "").includes("admin_subscription_grants")) {
      await db.batch(statements(viewSql).map(statement => db.prepare(statement)));
    }
  })().catch(error => { ready.delete(db); throw error; }));
  return ready.get(db);
}

const json = (value, status = 200) => new Response(JSON.stringify(value), {
  status, headers: { "content-type": "application/json", "cache-control": "no-store", "access-control-allow-origin": "*" },
});
class Invalid extends Error {}
const fail = message => { throw new Invalid(message); };

function timeRange(value, label, optional = false) {
  const from = value?.from, to = value?.to;
  if (optional && from == null && to == null) return null;
  if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to) || from <= 0 || to <= from) fail(`请选择有效的${label}时间段`);
  if (to - from > MAX_RANGE) fail(`${label}时间段最长 400 天`);
  return { from, to };
}

function userIds(value, required) {
  if (value == null && !required) return [];
  if (!Array.isArray(value)) fail("用户 ID 格式无效");
  const ids = [...new Set(value)];
  if (ids.some(id => !Number.isSafeInteger(id) || id <= 0)) fail("用户 ID 必须是正整数");
  if (required && !ids.length) fail("请至少填写一个用户 ID");
  if (ids.length > 2000) fail("单次最多 2000 个用户 ID");
  return ids;
}

/** Normalizes the audience and builds the WHERE clause over `users`. */
export function resolveAudience(input, now) {
  const audience = input && typeof input === "object" ? input : {};
  const type = audience.type;
  if (!AUDIENCES.has(type)) fail("请选择目标用户");
  const includeBanned = audience.includeBanned === true;
  const normalized = { type, includeBanned };
  const where = [], args = [];
  const active = "SELECT user_id FROM account_subscription_entitlements WHERE source<>'promotion' AND starts_at<=? AND expires_at>?";
  if (type === "all") where.push("1=1");
  if (type === "users") {
    normalized.userIds = userIds(audience.userIds, true);
    where.push("id IN (" + normalized.userIds.map(() => "?").join(",") + ")");
    args.push(...normalized.userIds);
  }
  if (type === "login") {
    normalized.range = timeRange(audience.range, "登录");
    where.push("id IN (SELECT user_id FROM account_logins WHERE created_at>=? AND created_at<?)");
    args.push(normalized.range.from, normalized.range.to);
  }
  if (type === "subscribed" || type === "unsubscribed") {
    where.push(`id ${type === "subscribed" ? "IN" : "NOT IN"} (${active})`);
    args.push(now, now);
  }
  if (type === "plan") {
    if (!HELD_PLANS.some(plan => plan.id === audience.planId)) fail("请选择套餐");
    normalized.planId = audience.planId;
    where.push(`id IN (${active} AND plan_id=?)`);
    args.push(now, now, audience.planId);
  }
  if (type === "affected") {
    normalized.range = timeRange(audience.range, "受影响", true);
    normalized.userIds = userIds(audience.userIds, false);
    if (!normalized.range && !normalized.userIds.length) fail("请选择受影响时间段，或填写用户 ID");
    const parts = [];
    if (normalized.range) {
      parts.push("id IN (SELECT user_id FROM usage_log WHERE status='unknown' AND created_at>=? AND created_at<?)",
        "id IN (SELECT user_id FROM tochat_requests WHERE status='unknown' AND created_at>=? AND created_at<?)");
      args.push(normalized.range.from, normalized.range.to, normalized.range.from, normalized.range.to);
    }
    if (normalized.userIds.length) {
      parts.push("id IN (" + normalized.userIds.map(() => "?").join(",") + ")");
      args.push(...normalized.userIds);
    }
    where.push("(" + parts.join(" OR ") + ")");
  }
  if (!includeBanned) where.push("COALESCE(banned,0)=0");
  return { normalized, where: where.join(" AND "), args };
}

function resolveAction(body) {
  const action = body.action;
  if (!ACTIONS.has(action)) fail("请选择操作");
  if (action === "cards") {
    const count = body.count ?? 1, days = body.days ?? 30;
    if (!Number.isSafeInteger(count) || count < 1 || count > 20) fail("每人发放 1 至 20 张");
    if (!Number.isSafeInteger(days) || days < 1 || days > 365) fail("重置卡有效期 1 至 365 天");
    return { action, count, days };
  }
  if (action === "plan") {
    const plan = GRANT_PLANS.find(item => item.id === body.planId), days = body.days ?? 30;
    if (!plan) fail("请选择要激活的套餐");
    if (!Number.isSafeInteger(days) || days < 1 || days > 3650) fail("套餐有效期 1 至 3650 天");
    return { action, planId: plan.id, days, plan };
  }
  return { action };
}

async function countAudience(db, audience) {
  return (await db.prepare("SELECT COUNT(*) AS n FROM users WHERE " + audience.where).bind(...audience.args).first()).n;
}

async function preview(env, body, now) {
  const audience = resolveAudience(body.audience, now);
  const matched = await countAudience(env.DB, audience);
  const sample = (await env.DB.prepare(
    "SELECT u.id, u.username, COALESCE(c.email,u.email) AS email FROM users u LEFT JOIN federated_account_contacts c ON c.user_id=u.id WHERE u.id IN (SELECT id FROM users WHERE " + audience.where + ") ORDER BY u.id DESC LIMIT 8"
  ).bind(...audience.args).all()).results;
  return json({ matched, sample, audience: audience.normalized });
}

async function apply(env, body, now) {
  const op = body.operationId;
  if (typeof op !== "string" || !/^[\w-]{8,100}$/.test(op)) fail("操作标识无效");
  const audience = resolveAudience(body.audience, now);
  const action = resolveAction(body);
  const { plan, ...actionRequest } = action;
  const request = JSON.stringify({ audience: audience.normalized, ...actionRequest });
  const prior = await env.DB.prepare("SELECT * FROM admin_grant_operations WHERE id=?").bind(op).first();
  if (prior) {
    if (prior.request !== request) fail("操作标识已用于其它请求");
    return json({ ok: true, replayed: true, operationId: op, matched: prior.matched, affected: prior.affected });
  }
  if (!Number.isSafeInteger(body.confirmCount) || body.confirmCount < 1) fail("请先预览目标用户");
  const matched = await countAudience(env.DB, audience);
  if (!matched) fail("没有匹配的用户");
  if (matched !== body.confirmCount) {
    return json({ code: "audience_changed", detail: `目标人数已变化（预览 ${body.confirmCount} 人，现在 ${matched} 人），请重新预览后再执行`, matched }, 409);
  }

  const db = env.DB;
  const targets = "SELECT user_id FROM admin_grant_targets WHERE operation_id=?";
  const batch = [
    db.prepare("INSERT INTO admin_grant_operations(id,action,request,created_at) VALUES(?,?,?,?)").bind(op, action.action, request, now),
    db.prepare("INSERT INTO admin_grant_targets(operation_id,user_id) SELECT ?, id FROM users WHERE " + audience.where).bind(op, ...audience.args),
    // Aborts the whole batch if the audience changed between the count above and this transaction.
    db.prepare("INSERT INTO admin_grant_guard(ok) SELECT CASE WHEN COUNT(*)=? THEN 1 ELSE 0 END FROM admin_grant_targets WHERE operation_id=?").bind(body.confirmCount, op),
    db.prepare("DELETE FROM admin_grant_guard"),
  ];
  let affected;
  if (action.action === "cards") {
    batch.push(db.prepare(
      "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?) " +
      "INSERT INTO quota_reset_cards(id,user_id,operation_id,issued_at,expires_at) " +
      "SELECT lower(hex(randomblob(16))), t.user_id, ?, ?, ? FROM admin_grant_targets t CROSS JOIN n WHERE t.operation_id=?"
    ).bind(action.count, op, now, now + action.days * DAY, op));
    affected = "(SELECT COUNT(DISTINCT user_id) FROM quota_reset_cards WHERE operation_id=?)";
  } else if (action.action === "reset") {
    batch.push(db.prepare(
      "INSERT INTO quota_reset_events(id,user_id,operation_id,created_at) SELECT ?||'_'||t.user_id, t.user_id, ?, ? FROM admin_grant_targets t " +
      "WHERE t.operation_id=? AND NOT EXISTS (SELECT 1 FROM usage_log WHERE user_id=t.user_id AND status='pending' AND created_at>?)"
    ).bind(op, op, now, op, now - BUSY_WINDOW));
    affected = "(SELECT COUNT(*) FROM quota_reset_events WHERE operation_id=?)";
  } else {
    const span = action.days * DAY, limits = plan.limits;
    batch.push(db.prepare(
      "INSERT INTO admin_subscription_grants(user_id,plan_id,plan_rank,starts_at,expires_at,five_hour_limit,week_limit,month_limit,operation_id,updated_at) " +
      "SELECT t.user_id, ?, ?, ?, ?, ?, ?, ?, ?, ? FROM admin_grant_targets t WHERE t.operation_id=? " +
      "ON CONFLICT(user_id) DO UPDATE SET " +
      "expires_at=CASE WHEN admin_subscription_grants.plan_id=excluded.plan_id AND admin_subscription_grants.expires_at>? THEN admin_subscription_grants.expires_at+? ELSE excluded.expires_at END, " +
      "starts_at=CASE WHEN admin_subscription_grants.plan_id=excluded.plan_id AND admin_subscription_grants.expires_at>? THEN admin_subscription_grants.starts_at ELSE excluded.starts_at END, " +
      "plan_id=excluded.plan_id, plan_rank=excluded.plan_rank, five_hour_limit=excluded.five_hour_limit, week_limit=excluded.week_limit, " +
      "month_limit=excluded.month_limit, operation_id=excluded.operation_id, updated_at=excluded.updated_at " +
      // Never cut short a higher admin-granted plan that is still running.
      "WHERE NOT (admin_subscription_grants.expires_at>? AND admin_subscription_grants.plan_rank>excluded.plan_rank)"
    ).bind(plan.id, plan.rank, now, now + span, (limits.fiveHour || 0) * CREDIT_SCALE, (limits.week || 0) * CREDIT_SCALE,
      (limits.month || 0) * CREDIT_SCALE, op, now, op, now, span, now, now));
    affected = "(SELECT COUNT(*) FROM admin_subscription_grants WHERE operation_id=?)";
  }
  batch.push(
    db.prepare(`UPDATE admin_grant_operations SET matched=(SELECT COUNT(*) FROM admin_grant_targets WHERE operation_id=?), affected=${affected} WHERE id=?`).bind(op, op, op),
    db.prepare("INSERT INTO admin_audit(action,user_id,detail,created_at) VALUES(?,NULL,?,?)").bind("grant-" + action.action, JSON.stringify({ operationId: op, ...JSON.parse(request) }), new Date(now).toISOString()),
  );
  try {
    await db.batch(batch);
  } catch (error) {
    const message = String(error?.message || error);
    if (/CHECK constraint failed/.test(message)) {
      return json({ code: "audience_changed", detail: "目标人数在执行时发生变化，请重新预览后再执行" }, 409);
    }
    if (/UNIQUE constraint failed: admin_grant_operations/.test(message)) {
      const row = await db.prepare("SELECT * FROM admin_grant_operations WHERE id=?").bind(op).first();
      if (row?.request === request) return json({ ok: true, replayed: true, operationId: op, matched: row.matched, affected: row.affected });
    }
    throw error;
  }
  const row = await db.prepare("SELECT matched, affected FROM admin_grant_operations WHERE id=?").bind(op).first();
  return json({
    ok: true, operationId: op, matched: row.matched, affected: row.affected,
    skipped: row.matched - row.affected,
    ...(action.action === "cards" ? { issuedCards: row.affected * action.count } : {}),
  });
}

async function history(env) {
  const { results } = await env.DB.prepare(
    "SELECT id, action, request, matched, affected, created_at FROM admin_grant_operations ORDER BY created_at DESC LIMIT 50"
  ).all();
  return json({ operations: results.map(row => ({ ...row, request: JSON.parse(row.request) })) });
}

export async function handleAdminGrants(request, env) {
  const path = new URL(request.url).pathname.replace(/\/+$/, "");
  const now = Date.now();
  try {
    await ensureAdminGrantsSchema(env.DB);
    if (path === "/admin/grants/options" && request.method === "GET") {
      const logins = await env.DB.prepare("SELECT MIN(created_at) AS first, MIN(CASE WHEN estimated=0 THEN created_at END) AS exact FROM account_logins").first();
      return json({ plans: GRANT_PLANS, heldPlans: HELD_PLANS, loginsSince: logins.first, exactLoginsSince: logins.exact, serverTime: now });
    }
    if (path === "/admin/grants/history" && request.method === "GET") return await history(env);
    if (request.method !== "POST" || !["/admin/grants/preview", "/admin/grants/apply"].includes(path)) {
      return json({ detail: "Not Found" }, 404);
    }
    let body;
    try { body = await request.json(); } catch { fail("请求格式无效"); }
    if (!body || typeof body !== "object") fail("请求格式无效");
    return path.endsWith("/preview") ? await preview(env, body, now) : await apply(env, body, now);
  } catch (error) {
    if (error instanceof Invalid) return json({ detail: error.message }, 422);
    console.error("admin grants failed", error?.message);
    return json({ detail: "操作失败，请稍后重试" }, 500);
  }
}
