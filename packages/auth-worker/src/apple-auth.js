import schema from '../migrations/0014_apple_auth.sql';
import {authJSON,authError,authLimit,readAuthBody,randomToken,digest} from './auth-security.js';
import {verifiedProviderEmail} from './auth-registration.js';
import {signInOrBeginRegistration} from './federated-auth.js';
import {fetchProvider,identityTokenVerifier} from './provider-id-token.js';

const initialized=new WeakMap();
const issuer='https://appleid.apple.com';
const defaultAudience='com.cogniticteam.tora';
const challengeTTL=5*60*1000;
export const appleTransport=env=>env.APPLE_AUTH_HTTP||fetch;
export const fetchApple=fetchProvider;
async function ensure(db){
 if(!initialized.has(db))initialized.set(db,db.exec(schema).catch(error=>{initialized.delete(db);throw error;}));
 await initialized.get(db);
}

/** Native identity tokens are accepted only for our App ID and a fresh, single-use server nonce. */
export const verifyAppleIdentityToken=identityTokenVerifier({keysURL:issuer+'/auth/keys',issuers:[issuer],defaultAudience});

export async function appleLinkState(db,userID){
 await ensure(db);
 const identity=await db.prepare('SELECT email FROM apple_identities WHERE user_id=?').bind(userID).first();
 return{linked:!!identity,email:identity?.email||null};
}

export async function handleAppleAuth(request,env,user,{createSession},fetcher=appleTransport(env)){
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
 const verifiedEmail=verifiedProviderEmail(claims);
 if(intent==='link'){
  const existing=await env.DB.prepare('SELECT user_id FROM apple_identities WHERE subject=?').bind(claims.sub).first();
  if(existing&&existing.user_id!==user.id)return authError('apple_already_linked','此 Apple 账号已绑定其他账号',409);
  const linked=await env.DB.prepare('SELECT subject FROM apple_identities WHERE user_id=?').bind(user.id).first();
  if(linked&&linked.subject!==claims.sub)return authError('apple_already_linked','当前账号已绑定其他 Apple 账号',409);
  if(!existing){
   try{await env.DB.prepare('INSERT INTO apple_identities(subject,user_id,email,created_at) VALUES(?,?,?,?)').bind(claims.sub,user.id,verifiedEmail,Date.now()).run();}
   catch{return authError('apple_already_linked','此 Apple 账号已绑定其他账号',409);}
  }
  return authJSON({ok:true,...await appleLinkState(env.DB,user.id)});
 }
 return signInOrBeginRegistration(env.DB,{provider:'apple',subject:claims.sub,email:verifiedEmail},createSession);
}
