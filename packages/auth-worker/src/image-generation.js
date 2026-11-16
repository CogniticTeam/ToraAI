import schema from '../migrations/0015_image_generation.sql';

export const IMAGE_MODELS = Object.freeze({
 'doubao-seedream-5-0-flash-260915':1,
 'doubao-seedream-5-5-261028':4,
 'doubao-seedream-5-0-pro-260628':10,
});
const endpoint='https://ark.cn-beijing.volces.com/api/v3/images/generations';
const schemas=new WeakMap();
const json=(value,status=200)=>Response.json(value,{status,headers:{'cache-control':'no-store'}});
const fail=(code,detail,status)=>json({code,detail},status);
const exhausted=()=>fail('image_quota_exhausted','额度不足，请明日再来',429);
function ensure(db){
 let promise=schemas.get(db);
 if(!promise){promise=db.batch(schema.trim().split(/(?<=;)\s*(?=CREATE)/).map(query=>db.prepare(query))).catch(error=>{schemas.delete(db);throw error;});schemas.set(db,promise);}
 return promise;
}
export function imageQuotaPeriod(now=Date.now()){
 const day=new Date(now+8*3600000).toISOString().slice(0,10);
 return{day,resets_at:Date.parse(day+'T00:00:00+08:00')+86400000};
}
export async function imageQuota(db,userID,now=Date.now()){
 const period=imageQuotaPeriod(now);
 const row=await db.prepare('SELECT used_units FROM image_generation_days WHERE user_id=? AND day=?').bind(userID,period.day).first();
 return{available:(60-(row?.used_units||0))/2,limit:30,server_now:now,...period};
}
const requestID=value=>typeof value==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
async function fingerprint(body){
 const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify([body.model,body.prompt,body.images||[]])));
 return Array.from(new Uint8Array(digest),n=>n.toString(16).padStart(2,'0')).join('');
}
function resultURL(raw){
 try{const url=new URL(raw);if(url.protocol==='https:'&&!url.username&&!url.password&&url.hostname&&!url.hash&&raw.length<8192)return url.href;}catch{}
 return null;
}
async function receipt(db,user,row,now=Date.now()){
 return{request_id:row.request_id,status:row.status,model:row.model,url:row.status==='complete'?row.result_url:undefined,
  code:row.error_code||undefined,quota:await imageQuota(db,user.id,now)};
}
async function generate(db,user,row,body,key,fetcher){
 let failureCode='image_provider_failed';
 try{
  const payload={model:body.model,prompt:body.prompt,size:'2K',response_format:'url',watermark:false,
   ...(body.images?.length?{image:body.images}:{}),stream:false};
  const call=async model=>{
   const response=await fetcher(endpoint,{method:'POST',redirect:'manual',headers:{'content-type':'application/json',authorization:'Bearer '+key},body:JSON.stringify({...payload,model}),signal:AbortSignal.timeout(180000)});
   const raw=await response.text();if(raw.length>1000000)throw Error('image_provider_failed');
   return{response,data:JSON.parse(raw)};
  };
  let {response:upstream,data}=await call(body.model);
  if(!upstream.ok){
   const code=String(data.error?.code||'unknown').replace(/[^A-Za-z0-9_.-]/g,'').slice(0,100);
   const detail=String(data.error?.message||'').split(key).join('[redacted]').replace(/https?:\/\/\S+|data:image\/\S+/g,'[redacted]').slice(0,300);
   failureCode='image_provider_failed|'+code+'|'+detail;
   throw Error('image_provider_failed');
  }
  const url=Array.isArray(data.data)&&data.data.length===1?resultURL(data.data[0]?.url):null;
  if(!url)throw Error('image_provider_failed');
  await db.prepare("UPDATE image_generation_requests SET status='complete',result_url=? WHERE user_id=? AND request_id=? AND status='pending'").bind(url,user.id,row.request_id).run();
 }catch{
  // Provider failures and unreadable responses never consume the user's daily allowance.
  await db.prepare("UPDATE image_generation_requests SET status='failed',error_code=? WHERE user_id=? AND request_id=? AND status='pending'").bind(failureCode,user.id,row.request_id).run();
 }
}

/** Account-scoped, idempotent single-image jobs. A server clock and atomic SQL triggers own the budget. */
export async function handleImageGeneration(request,env,ctx,user,{fetcher=fetch,key=env.ARK_SERVICES_API_KEY||env.SEEDREAM_API_KEY||env.ARK_API_KEY,now=Date.now()}={}){
 if(!user)return fail('unauthorized','请先登录',401);
 if(user.banned)return fail('account_banned','账户已被封禁',403);
 await ensure(env.DB);
 const path=new URL(request.url).pathname;
 if(request.method==='GET'&&path==='/tochat/images/quota'){
  await env.DB.prepare("UPDATE image_generation_requests SET status='failed',error_code='image_provider_failed' WHERE user_id=? AND status='pending' AND created_at<?").bind(user.id,now-600000).run();
  return json(await imageQuota(env.DB,user.id,now));
 }
 if(request.method==='GET'&&path.startsWith('/tochat/images/requests/')){
  const id=path.slice('/tochat/images/requests/'.length);
  if(!requestID(id))return fail('image_request_invalid','生图请求无效',400);
  const row=await env.DB.prepare('SELECT * FROM image_generation_requests WHERE user_id=? AND request_id=?').bind(user.id,id).first();
  return row?json(await receipt(env.DB,user,row,now)):fail('image_request_missing','生图记录不存在',404);
 }
 if(request.method!=='POST'||path!=='/tochat/images/generations')return fail('not_found','Not Found',404);
 if(!key)return fail('image_unavailable','生图服务暂不可用，请稍后重试',503);
 let body;
 try{
  if(Number(request.headers.get('content-length'))>16000000)return fail('image_request_large','图片内容过大',413);
  const raw=await request.text();if(raw.length>16000000)return fail('image_request_large','图片内容过大',413);
  body=JSON.parse(raw);
 }catch{return fail('image_request_invalid','生图请求无效',400);}
 if(!Object.hasOwn(IMAGE_MODELS,body?.model)||!requestID(body?.request_id)||typeof body.prompt!=='string'||!body.prompt.trim()||body.prompt.length>8000||
  body.images!==undefined&&(!Array.isArray(body.images)||body.images.length>6||body.images.some(image=>typeof image!=='string'||!/^data:image\/(?:jpeg|png|webp);base64,[A-Za-z0-9+/]+=*$/.test(image))))return fail('image_request_invalid','生图请求无效',400);
 body.prompt=body.prompt.trim();
 const hash=await fingerprint(body);
 let prior=await env.DB.prepare('SELECT * FROM image_generation_requests WHERE user_id=? AND request_id=?').bind(user.id,body.request_id).first();
 if(prior)return prior.fingerprint===hash?json(await receipt(env.DB,user,prior,now),prior.status==='pending'?202:200):fail('image_request_conflict','生图请求标识已使用',409);
 const period=imageQuotaPeriod(now),units=IMAGE_MODELS[body.model];
 try{
  await env.DB.batch([
   env.DB.prepare('INSERT OR IGNORE INTO image_generation_days(user_id,day) VALUES(?,?)').bind(user.id,period.day),
   env.DB.prepare("INSERT INTO image_generation_requests(user_id,request_id,day,model,fingerprint,units,status,created_at) VALUES(?,?,?,?,?,?,'pending',?)").bind(user.id,body.request_id,period.day,body.model,hash,units,now),
  ]);
 }catch(error){
  prior=await env.DB.prepare('SELECT * FROM image_generation_requests WHERE user_id=? AND request_id=?').bind(user.id,body.request_id).first();
  if(prior)return prior.fingerprint===hash?json(await receipt(env.DB,user,prior,now),prior.status==='pending'?202:200):fail('image_request_conflict','生图请求标识已使用',409);
  if(String(error?.message).includes('IMAGE_QUOTA_EXHAUSTED'))return exhausted();
  throw error;
 }
 const row={request_id:body.request_id,status:'pending',model:body.model};
 const work=generate(env.DB,user,row,body,key,fetcher);
 if(ctx?.waitUntil)ctx.waitUntil(work);
 // Keep the initiating request alive: waitUntil alone is capped after the response is returned.
 await work;
 const finished=await env.DB.prepare('SELECT * FROM image_generation_requests WHERE user_id=? AND request_id=?').bind(user.id,row.request_id).first();
 return json(await receipt(env.DB,user,finished,now));
}
