import {appleTransport,fetchApple,verifyAppleIdentityToken} from './apple-auth.js';
import {authJSON,authError,authLimit,randomToken,digest} from './auth-security.js';
import {isValidEmail} from './auth-registration.js';
const audience=env=>env.APPLE_APP_BUNDLE_ID||'com.cogniticteam.tora';
export const appleRevocationConfigured=env=>!!(env.APPLE_CLIENT_SECRET||(env.APPLE_TEAM_ID&&env.APPLE_KEY_ID&&env.APPLE_PRIVATE_KEY));
async function ensure(db){await db.prepare('CREATE TABLE IF NOT EXISTS apple_deletion_challenges(id TEXT PRIMARY KEY,user_id INTEGER NOT NULL,nonce_hash TEXT NOT NULL,created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL)').run();}
export async function appleDeletionChallenge(request,env,user){
 if(!user)return authError('unauthorized','请先登录',401);
 if(!appleRevocationConfigured(env))return authError('apple_revocation_unavailable','Apple 账号注销服务尚未完成配置',503);
 if(!await authLimit(env.DB,'apple-delete:'+user.id,6,600000))return authError('rate_limited','请稍后重试',429);
 await ensure(env.DB);const id=randomToken(),nonce=randomToken(),now=Date.now();
 await env.DB.prepare('DELETE FROM apple_deletion_challenges WHERE expires_at<=?').bind(now).run();
 await env.DB.prepare('INSERT INTO apple_deletion_challenges VALUES(?,?,?,?,?)').bind(id,user.id,await digest(nonce),now,now+300000).run();
 return authJSON({id,nonce,expires_at:now+300000});
}
export async function appleDeletionCapability(env,user){
 if(!user)return authError('unauthorized','请先登录',401);
 const tables=await env.DB.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name='apple_identities'").first();
 const linked=tables?await env.DB.prepare('SELECT subject FROM apple_identities WHERE user_id=?').bind(user.id).first():null;
 return authJSON({appleRequired:!!linked,revocationAvailable:appleRevocationConfigured(env),emailRequired:isValidEmail(user.email)});
}
async function clientSecret(env){
 if(env.APPLE_CLIENT_SECRET)return env.APPLE_CLIENT_SECRET;
 if(!appleRevocationConfigured(env))throw Error('apple_revocation_unavailable');
 const b64=bytes=>btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replaceAll('=','');
 const now=Math.floor(Date.now()/1000),encode=value=>b64(new TextEncoder().encode(JSON.stringify(value)));
 const header=encode({alg:'ES256',kid:env.APPLE_KEY_ID}),body=encode({iss:env.APPLE_TEAM_ID,iat:now,exp:now+300,aud:'https://appleid.apple.com',sub:audience(env)});
 const pem=env.APPLE_PRIVATE_KEY.replaceAll('\\n','\n').replace(/-----[^-]+-----|\s/g,'');
 const key=await crypto.subtle.importKey('pkcs8',Uint8Array.from(atob(pem),x=>x.charCodeAt(0)),{name:'ECDSA',namedCurve:'P-256'},false,['sign']);
 const input=header+'.'+body,signature=await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},key,new TextEncoder().encode(input));
 return input+'.'+b64(new Uint8Array(signature));
}
export async function revokeAppleForDeletion(env,user,proof,{fetcher=appleTransport(env)}={}){
 const table=await env.DB.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name='apple_identities'").first();
 const linked=table?await env.DB.prepare('SELECT subject FROM apple_identities WHERE user_id=?').bind(user.id).first():null;
 if(!linked)return false;
 if(!appleRevocationConfigured(env))throw Error('apple_revocation_unavailable');
 if(!proof||typeof proof.challengeID!=='string'||typeof proof.identityToken!=='string'||typeof proof.authorizationCode!=='string'||!proof.authorizationCode||proof.authorizationCode.length>4096)throw Error('apple_deletion_proof_required');
 await ensure(env.DB);
 const challenge=await env.DB.prepare('SELECT * FROM apple_deletion_challenges WHERE id=? AND user_id=? AND expires_at>?').bind(proof.challengeID,user.id,Date.now()).first();
 if(!challenge)throw Error('apple_deletion_proof_required');
 const claims=await verifyAppleIdentityToken(proof.identityToken,{audience:audience(env),nonceHash:challenge.nonce_hash,createdAt:challenge.created_at,fetcher});
 if(claims.sub!==linked.subject)throw Error('apple_deletion_proof_required');
 const consumed=await env.DB.prepare('DELETE FROM apple_deletion_challenges WHERE id=? AND user_id=? RETURNING id').bind(challenge.id,user.id).first();
 if(!consumed)throw Error('apple_deletion_proof_required');
 const secret=await clientSecret(env);
 const exchanged=await fetchApple(fetcher,'https://appleid.apple.com/auth/token',{method:'POST',redirect:'manual',signal:AbortSignal.timeout(12000),headers:{'content-type':'application/x-www-form-urlencoded'},body:new URLSearchParams({grant_type:'authorization_code',code:proof.authorizationCode,client_id:audience(env),client_secret:secret})});
 if(!exchanged.ok)throw Error('apple_deletion_proof_required');
 const result=await exchanged.json(),token=result.refresh_token||result.access_token;
 if(typeof token!=='string'||!token)throw Error('apple_revocation_failed');
 // Bind the exchanged code to the same signed Apple subject, not just a second token's existence.
 const exchangedClaims=await verifyAppleIdentityToken(result.id_token,{audience:audience(env),nonceHash:challenge.nonce_hash,createdAt:challenge.created_at,fetcher});
 if(exchangedClaims.sub!==linked.subject)throw Error('apple_deletion_proof_required');
 const revoked=await fetchApple(fetcher,'https://appleid.apple.com/auth/revoke',{method:'POST',redirect:'manual',signal:AbortSignal.timeout(12000),headers:{'content-type':'application/x-www-form-urlencoded'},body:new URLSearchParams({client_id:audience(env),client_secret:secret,token,token_type_hint:result.refresh_token?'refresh_token':'access_token'})});
 if(!revoked.ok)throw Error('apple_revocation_failed');
 return true;
}
