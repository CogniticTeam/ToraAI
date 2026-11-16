import schema from '../migrations/0014_apple_auth.sql';
import {authJSON,authError,authLimit,readAuthBody,randomToken,digest} from './auth-security.js';

const initialized=new WeakMap(),keyCaches=new WeakMap();
const issuer='https://appleid.apple.com';
const defaultAudience='com.cogniticteam.tora';
const challengeTTL=5*60*1000;
async function ensure(db){
 if(!initialized.has(db))initialized.set(db,db.exec(schema).catch(error=>{initialized.delete(db);throw error;}));
 await initialized.get(db);
}
function decodePart(value){
 if(!/^[A-Za-z0-9_-]+$/.test(value))throw new Error('invalid_token');
 return Uint8Array.from(atob(value.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));
}
async function appleKey(kid,fetcher){
 let cache=keyCaches.get(fetcher),now=Date.now();
 if(!cache||cache.expiresAt<=now||(!cache.keys.some(k=>k.kid===kid)&&now-cache.fetchedAt>60000)){
  // Workers supports follow/manual, but rejects redirect:error before sending.
  // Never follow a key endpoint redirect; response.ok below also rejects 3xx.
  let response;try{response=await fetcher(issuer+'/auth/keys',{redirect:'manual',signal:AbortSignal.timeout(10000)});}catch{throw new Error('provider_unavailable');}
  if(!response.ok)throw new Error('provider_unavailable');
  const raw=await response.text();
  if(raw.length>65536)throw new Error('provider_unavailable');
  const document=JSON.parse(raw);
  if(!Array.isArray(document.keys)||document.keys.length>20)throw new Error('provider_unavailable');
  cache={keys:document.keys,fetchedAt:now,expiresAt:now+3600000};keyCaches.set(fetcher,cache);
 }
 const key=cache.keys.find(key=>key.kid===kid&&key.kty==='RSA'&&key.alg==='RS256'&&(!key.use||key.use==='sig'));
 if(!key)throw new Error('invalid_token');
 return crypto.subtle.importKey('jwk',key,{name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['verify']);
}

/** Native identity tokens are accepted only for our App ID and a fresh, single-use server nonce. */
export async function verifyAppleIdentityToken(token,{audience=defaultAudience,nonceHash,createdAt=0,fetcher=fetch}={}){
 if(typeof token!=='string'||token.length>16384)throw new Error('invalid_token');
 const parts=token.split('.');if(parts.length!==3)throw new Error('invalid_token');
 const header=JSON.parse(new TextDecoder().decode(decodePart(parts[0])));
 const claims=JSON.parse(new TextDecoder().decode(decodePart(parts[1])));
 const now=Math.floor(Date.now()/1000);
 if(header.alg!=='RS256'||typeof header.kid!=='string'||header.kid.length>128||claims.iss!==issuer||claims.aud!==audience||
  typeof claims.sub!=='string'||!claims.sub||claims.sub.length>255||claims.nonce!==nonceHash||
  !Number.isFinite(claims.exp)||claims.exp<=now||!Number.isFinite(claims.iat)||claims.iat>now+60||claims.iat<Math.floor(createdAt/1000)-60)throw new Error('invalid_token');
 const key=await appleKey(header.kid,fetcher);
 if(!await crypto.subtle.verify('RSASSA-PKCS1-v1_5',key,decodePart(parts[2]),new TextEncoder().encode(parts[0]+'.'+parts[1])))throw new Error('invalid_token');
 return claims;
}

export async function appleLinkState(db,userID){
 await ensure(db);
 const identity=await db.prepare('SELECT email FROM apple_identities WHERE user_id=?').bind(userID).first();
 return{linked:!!identity,email:identity?.email||null};
}

export async function handleAppleAuth(request,env,user,{createSession,makeSalt,hashPassword},fetcher=fetch){
 await ensure(env.DB);
 const path=new URL(request.url).pathname,method=request.method;
 if(path==='/auth/apple'&&method==='GET')return user&&!user.banned?authJSON(await appleLinkState(env.DB,user.id)):authError('unauthorized','请先登录',401);
 if(method!=='POST')return authError('method_not_allowed','请求方法无效',405);
 if(!await authLimit(env.DB,`apple-ip:${request.headers.get('cf-connecting-ip')||'local'}`,40))return authError('auth_rate_limited','操作过于频繁，请稍后重试',429);
 let body;try{body=await readAuthBody(request);}catch{return authError('invalid_input','请求内容过大',413);}
 if(path==='/auth/apple/challenge'){
  const intent=body.intent;
  if(!['login','link'].includes(intent))return authError('invalid_input','授权用途无效',400);
  if(intent==='link'&&(!user||user.banned))return authError('unauthorized','请先登录',401);
  const id=randomToken(),nonce=randomToken(),now=Date.now();
  await env.DB.prepare('DELETE FROM apple_auth_challenges WHERE id IN (SELECT id FROM apple_auth_challenges WHERE expires_at<=? ORDER BY expires_at LIMIT 128)').bind(now).run();
  await env.DB.prepare('INSERT INTO apple_auth_challenges(id,nonce_hash,intent,user_id,created_at,expires_at) VALUES(?,?,?,?,?,?)')
   .bind(id,await digest(nonce),intent,intent==='link'?user.id:null,now,now+challengeTTL).run();
  return authJSON({id,nonce,expires_at:now+challengeTTL});
 }
 if(!['/auth/apple/login','/auth/apple/link'].includes(path))return authError('not_found','接口不存在',404);
 const intent=path.endsWith('/link')?'link':'login';
 if(intent==='link'&&(!user||user.banned))return authError('unauthorized','请先登录',401);
 if(typeof body.challenge_id!=='string'||body.challenge_id.length!==64)return authError('apple_authorization_invalid','Apple 授权已过期，请重新授权',401);
 const challenge=await env.DB.prepare('SELECT * FROM apple_auth_challenges WHERE id=? AND intent=? AND expires_at>?').bind(body.challenge_id,intent,Date.now()).first();
 if(!challenge||(intent==='link'&&challenge.user_id!==user.id))return authError('apple_authorization_invalid','Apple 授权已过期，请重新授权',401);
 let claims;
 try{claims=await verifyAppleIdentityToken(body.identity_token,{audience:env.APPLE_APP_BUNDLE_ID||defaultAudience,nonceHash:challenge.nonce_hash,createdAt:challenge.created_at,fetcher});}
 catch(error){return authError(error?.message==='provider_unavailable'?'apple_unavailable':'apple_authorization_invalid','Apple 授权未完成，请重试',error?.message==='provider_unavailable'?503:401);}
 const used=await env.DB.prepare('DELETE FROM apple_auth_challenges WHERE id=? AND intent=? AND expires_at>? RETURNING id').bind(challenge.id,intent,Date.now()).first();
 if(!used)return authError('apple_authorization_invalid','Apple 授权已过期，请重新授权',401);
 const existing=await env.DB.prepare('SELECT user_id FROM apple_identities WHERE subject=?').bind(claims.sub).first();
 const verifiedEmail=(claims.email_verified===true||claims.email_verified==='true')&&typeof claims.email==='string'&&/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(claims.email)&&claims.email.length<=254?claims.email.toLowerCase():null;
 if(intent==='link'){
  if(existing&&existing.user_id!==user.id)return authError('apple_already_linked','此 Apple 账号已绑定其他账号',409);
  const linked=await env.DB.prepare('SELECT subject FROM apple_identities WHERE user_id=?').bind(user.id).first();
  if(linked&&linked.subject!==claims.sub)return authError('apple_already_linked','当前账号已绑定其他 Apple 账号',409);
  if(!existing){
   try{await env.DB.prepare('INSERT INTO apple_identities(subject,user_id,email,created_at) VALUES(?,?,?,?)').bind(claims.sub,user.id,verifiedEmail,Date.now()).run();}
   catch{return authError('apple_already_linked','此 Apple 账号已绑定其他账号',409);}
  }
  return authJSON({ok:true,...await appleLinkState(env.DB,user.id)});
 }
 let userID=existing?.user_id;
 if(!userID){
  if(!verifiedEmail)return authError('apple_email_required','请允许 Apple 提供邮箱后重试',422);
  // Matching an email is never permission to attach a new external identity to an existing account.
  if(await env.DB.prepare('SELECT id FROM users WHERE email=?').bind(verifiedEmail).first())return authError('apple_link_required','请先登录现有账号，再到账号管理中绑定 Apple',409);
  const salt=await makeSalt(),hash=await hashPassword(randomToken(),salt),username='apple_'+randomToken().slice(0,16);
  try{
   await env.DB.batch([
    env.DB.prepare('INSERT INTO users(email,salt,hash,created_at,username) VALUES(?,?,?,?,?)').bind(verifiedEmail,salt,hash,new Date().toISOString(),username),
    env.DB.prepare('INSERT INTO apple_identities(subject,user_id,email,created_at) VALUES(?,(SELECT id FROM users WHERE email=?),?,?)').bind(claims.sub,verifiedEmail,verifiedEmail,Date.now())
   ]);
  }catch{return authError('apple_link_required','请先登录现有账号，再到账号管理中绑定 Apple',409);}
  userID=(await env.DB.prepare('SELECT user_id FROM apple_identities WHERE subject=?').bind(claims.sub).first())?.user_id;
 }
 const account=await env.DB.prepare('SELECT id,banned FROM users WHERE id=?').bind(userID).first();
 if(!account||account.banned)return authError('account_unavailable','此账号目前不可用',403);
 return authJSON({token:await createSession(env.DB,userID)});
}
