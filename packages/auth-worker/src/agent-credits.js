import {CREDIT_SCALE,WINDOWS,PLANS,usageCost,usageTokens} from './subscription-plans.js';
function readSubscriptionRow(db,userId,now){
 return db.prepare(`
  SELECT plan_id,expires_at,five_hour_limit,week_limit,month_limit,source,promotion_id
  FROM account_subscription_entitlements WHERE user_id=? AND starts_at<=? AND expires_at>?
  ORDER BY plan_rank DESC, source_priority DESC, expires_at DESC LIMIT 1
 `).bind(userId,now,now).first();
}

function summarizeSubscription(row){
 if(!row)return null;
 return {
  planId:row.plan_id,name:PLANS.find(plan=>plan.id===row.plan_id)?.name,
  expiresAt:new Date(row.expires_at).toISOString(),source:row.source,
  ...(row.promotion_id?{promotionId:row.promotion_id}:{}),
 };
}

export async function readActiveSubscription(db,userId,now=Date.now()){
 return summarizeSubscription(await readSubscriptionRow(db,userId,now));
}

export async function readAgentQuota(db,userId,now=Date.now()){
 const subscription=await readSubscriptionRow(db,userId,now);
 const windows=[];
 const reset=await db.prepare('SELECT * FROM quota_reset_state WHERE user_id=?').bind(userId).first();
 if(subscription)for(const [key,column] of [['fiveHour','five_hour_limit'],['week','week_limit'],['month','month_limit']]){
  const limit=subscription[column];if(!limit)continue;const span=WINDOWS[key];
  // Usage covered by a free promotion never counts against a paid plan afterwards.
  const row=await db.prepare('SELECT COALESCE(SUM(credit_micro),0) AS used,COALESCE(SUM(credit_micro+held_micro),0) AS committed,MIN(CASE WHEN credit_micro+held_micro>0 THEN created_at END) AS oldest FROM usage_log WHERE user_id=? AND rowid>? AND created_at>? AND (? OR NOT EXISTS(SELECT 1 FROM promotion_usage AS promoted WHERE promoted.user_id=usage_log.user_id AND promoted.request_id=usage_log.request_id))').bind(userId,reset?.reset_seq??0,now-span,subscription.promotion_id?1:0).first();
  windows.push({key,remainingPercent:Math.max(0,Math.min(100,(limit-row.used)/limit*100)),resetAt:row.oldest?new Date(row.oldest+span).toISOString():reset?new Date(reset.reset_at+Math.max(1,Math.floor((now-reset.reset_at)/span)+1)*span).toISOString():null,availableMicro:Math.max(0,limit-row.committed),limitMicro:limit});
 }
 const availableMicro=windows.length?Math.min(...windows.map(window=>window.availableMicro)):0;
 return {subscription:summarizeSubscription(subscription),remainingPercent:windows.length?Math.min(...windows.map(window=>window.remainingPercent)):0,canUseAgent:availableMicro>0,windows,availableMicro};
}
export const publicQuota=quota=>({subscription:quota.subscription,remainingPercent:quota.remainingPercent,canUseAgent:quota.canUseAgent,windows:quota.windows.map(({key,remainingPercent,resetAt})=>({key,remainingPercent,resetAt}))});
export function reserveCreditStatement(db,{userId,requestId,model,feature,reserved,now}){return db.prepare('INSERT INTO usage_log(user_id,request_id,model,feature,held_micro,created_at) VALUES(?,?,?,?,?,?)').bind(userId,requestId,model,feature,reserved,now);}
export async function progressCredit(db,userId,requestId,estimated){await db.prepare("UPDATE usage_log SET credit_micro=MIN(credit_micro+held_micro,?),held_micro=MAX(0,credit_micro+held_micro-?) WHERE user_id=? AND request_id=? AND status='pending'").bind(estimated,estimated,userId,requestId).run();}
export function settleCreditStatement(db,{userId,requestId,model,usage,failed=false,unknown=false,env={},hasAudio=false}){
 const tokens=usageTokens(usage,{audioRequired:hasAudio,withAudio:hasAudio});const amount=tokens?usageCost(model,tokens,env):null;
 // Unknown/cancelled usage retains the reservation rather than permitting free retries.
 return db.prepare("UPDATE usage_log SET credit_micro=CASE WHEN ? THEN 0 WHEN ? IS NOT NULL THEN MIN(credit_micro+held_micro,?) ELSE credit_micro+held_micro END,held_micro=0,input_tokens=?,cached_tokens=?,output_tokens=?,status=?,finished_at=? WHERE user_id=? AND request_id=? AND status='pending'").bind(failed?1:0,amount,amount,tokens?.input??0,tokens?.cached??0,tokens?.output??0,failed?'failed':unknown||!tokens?'unknown':'settled',Date.now(),userId,requestId);
}
export async function settleCredit(db,params){return settleCreditStatement(db,params).run();}

