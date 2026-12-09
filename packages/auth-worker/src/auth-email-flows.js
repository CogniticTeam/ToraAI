import {FROM as MAIL_FROM,codeEmail} from '../regional-layers/ban-notices/tora-mail-en.mjs';
import {verifyTurnstile} from './human-verification.js';
import {invalidUsername,isValidEmail,registrationUsername,usernameTaken} from './auth-registration.js';
import {authJSON,authError,authEmailDispatchAllowed,authIPLimit,authAccountLimit,consumeEmailCode,digest,readAuthBody,randomToken,reserveEmailSend,releaseEmailSend,verifyEmailCode} from './auth-security.js';

const publicUser=(user,token)=>({token,email:user.email,username:user.username,createdAt:user.created_at,avatar:user.avatar??null});
const emailRegistered=()=>authError('email_registered','该邮箱已注册，请直接登录',409);
const invalidCode=()=>authError('invalid_code','验证码错误或已过期');
const rateLimited=()=>authError('auth_rate_limited','操作过于频繁，请稍后重试',429);

export async function sendEmailCode(env,{request,email,key=email,cooldownIdentity=key,purpose,label,userID}){
 if(!env.RESEND_API_KEY)return authError('email_unavailable','邮件服务暂不可用',503);
 const now=Date.now(),code=String(crypto.getRandomValues(new Uint32Array(1))[0]%1000000).padStart(6,'0');
 // Keep a still-valid code when a delivery attempt fails.
 const reservation=await reserveEmailSend(env.DB,key,purpose,cooldownIdentity);
 if(!reservation)return authError('email_cooldown','发送过于频繁，请稍后再试',429);
 if(!await authEmailDispatchAllowed(env.DB,request)){
  await releaseEmailSend(env.DB,reservation);
  return authError('email_dispatch_busy','邮件请求较密集，请稍后重试',429);
 }
 const codeHash=await digest(`${purpose}:${key}:${code}`);
 let sent=false;
 try{
  const result=await fetch('https://api.resend.com/emails',{method:'POST',headers:{authorization:`Bearer ${env.RESEND_API_KEY}`,'content-type':'application/json'},signal:AbortSignal.timeout(10000),body:JSON.stringify({from:MAIL_FROM,to:[email],...await codeEmail(env,label||purpose,code)})});sent=result.ok;
 }catch{/* No provider response or credentials are returned to the client. */}
 if(!sent){await releaseEmailSend(env.DB,reservation);return authError('email_unavailable','验证码发送失败，请稍后重试',502);}
 const stored=await env.DB.prepare('INSERT INTO auth_email_codes(email,user_id,purpose,code_hash,expires_at,sent_at,attempts) SELECT ?,?,?,?,?,?,0 WHERE EXISTS(SELECT 1 FROM auth_flow_limits WHERE id=? AND window=?) ON CONFLICT(email,purpose) DO UPDATE SET user_id=excluded.user_id,code_hash=excluded.code_hash,expires_at=excluded.expires_at,sent_at=excluded.sent_at,attempts=0 WHERE auth_email_codes.sent_at<=excluded.sent_at RETURNING code_hash').bind(key,userID,purpose,codeHash,now+600000,now,reservation.id,reservation.window).first();
 return stored?authJSON({ok:true}):authError('email_cooldown','发送过于频繁，请稍后再试',429);
}

export async function sendAccountDeletionCode(request,env,user){
 if(!user)return authError('unauthorized','请先登录',401);
 if(!isValidEmail(user.email))return authError('contact_email_missing','此账号未绑定联系邮箱，请通过已关联的账号确认注销。',422);
 return sendEmailCode(env,{request,email:user.email,key:user.login_email,purpose:'login',label:'注销',userID:user.id});
}

async function signUpWithEmail(env,email,body,password,helpers,ctx){
 const db=env.DB,username=registrationUsername(body.username);
 if(!username)return invalidUsername();
 // Desktop sends a 128px JPEG picked at sign-up; checked like POST /auth/avatar.
 const avatar=body.avatar==null||body.avatar===''?null:String(body.avatar);
 if(avatar&&(!/^data:image\/(png|jpeg|webp);base64,/.test(avatar)||avatar.length>300_000))return authError('invalid_avatar','头像格式不支持或图片过大',422);
 const emailExists=()=>db.prepare('SELECT id FROM users WHERE email=?').bind(email).first();
 const nameExists=()=>db.prepare('SELECT id FROM users WHERE username=?').bind(username).first();
 if(await emailExists())return emailRegistered();
 if(await nameExists())return usernameTaken();
 // Validate account details before spending one of the verification-code attempts.
 const proof=/^\d{6}$/.test(String(body.code??''))?await verifyEmailCode(db,email,'signup',body.code):null;
 if(!proof)return invalidCode();
 const salt=await helpers.makeSalt(),hash=await helpers.hashPassword(password,salt),createdAt=new Date().toISOString();
 const match="email=? AND purpose='signup' AND code_hash=? AND sent_at=? AND expires_at>?";
 const proofFields=[email,proof.code_hash,proof.sent_at,Date.now()];
 let result;
 try{
  [result]=await db.batch([
   db.prepare(`INSERT INTO users(email,salt,hash,created_at,username,avatar) SELECT ?,?,?,?,?,? FROM auth_email_codes WHERE ${match}`)
    .bind(email,salt,hash,createdAt,username,avatar,...proofFields),
   db.prepare(`DELETE FROM auth_email_codes WHERE ${match} AND changes()=1`).bind(...proofFields),
  ]);
 }catch(error){
  if(await emailExists())return emailRegistered();
  if(await nameExists())return usernameTaken();
  throw error;
 }
 if(!result.meta.changes)return invalidCode();
 const token=await helpers.createSession(db,result.meta.last_row_id);
 ctx?.waitUntil(helpers.sendWelcomeEmail(env,email).catch(()=>{}));
 return authJSON(publicUser({email,username,created_at:createdAt,avatar},token));
}

export async function handleAuthEmail(request,env,path,helpers,ctx){
 if(request.method!=='POST')return authError('method_not_allowed','Method Not Allowed',405);
 const body=await readAuthBody(request),email=String(body.email??'').trim().toLowerCase();
 if(!isValidEmail(email))return authError('invalid_email','邮箱格式不正确');
 if(path==='/auth/email-code'){
  const purpose=body.purpose;
  if(!['signup','login','reset'].includes(purpose))return authError('invalid_purpose','验证用途无效');
  // Only password recovery still requires a challenge; email ownership alone is not free_trial proof.
  if(purpose==='reset'&&!await verifyTurnstile(env,request,body['cf-turnstile-response'],'login'))return authError('human_verification_failed','人机验证失败，请重试',403);
  const user=await env.DB.prepare('SELECT id FROM users WHERE email=?').bind(email).first();
  if(purpose==='signup'&&user)return emailRegistered();
  if(purpose!=='signup'&&!user)return authJSON({ok:true});
  const label=purpose==='signup'?'注册':purpose==='reset'?'重置密码':'登录';
  return sendEmailCode(env,{request,email,purpose,label,userID:user?.id??null});
 }
 if(!await authIPLimit(env.DB,request)||!await authAccountLimit(env.DB,email))return rateLimited();
 if(path==='/auth/reset-verify'){
  const proof=/^\d{6}$/.test(String(body.code??''))?await consumeEmailCode(env.DB,email,'reset',body.code):null;
  if(!proof||!proof.user_id)return authError('invalid_code','验证码错误或已过期');
  const token=randomToken();await env.DB.prepare('INSERT INTO auth_password_resets(token_hash,email,user_id,expires_at) VALUES(?,?,?,?)').bind(await digest(token),email,proof.user_id,Date.now()+300000).run();
  return authJSON({resetToken:token});
 }
 const purpose=path==='/auth/email-login'?'login':path==='/auth/signup'?'signup':path==='/auth/reset-password'?'reset':null;
 if(!purpose)return authError('not_found','Not Found',404);
 const password=typeof body.password==='string'?body.password:'';
 if(purpose!=='login'&&(password.length<8||password.length>128))return authError('invalid_password','密码长度需为 8 至 128 位');
 if(purpose==='signup')return signUpWithEmail(env,email,body,password,helpers,ctx);
 let proof;
 if(purpose==='reset'){
  proof=await env.DB.prepare('DELETE FROM auth_password_resets WHERE token_hash=? AND email=? AND expires_at>? RETURNING email,user_id').bind(await digest(String(body.resetToken??'')),email,Date.now()).first();
  if(!proof)return authError('invalid_code','验证请求已过期，请重新获取验证码');
 }else{
  if(!/^\d{6}$/.test(String(body.code??'')))return authError('invalid_code','验证码错误或已过期');
  proof=await consumeEmailCode(env.DB,email,purpose,body.code);
  if(!proof)return authError('invalid_code','验证码错误或已过期');
 }
 const user=await env.DB.prepare('SELECT * FROM users WHERE email=? AND id=?').bind(email,proof.user_id??-1).first();
 if(!user)return invalidCode();
 if(purpose==='reset'){
  const salt=await helpers.makeSalt(),hash=await helpers.hashPassword(password,salt);
  await env.DB.batch([env.DB.prepare('UPDATE users SET salt=?,hash=? WHERE id=?').bind(salt,hash,user.id),env.DB.prepare('DELETE FROM sessions WHERE user_id=?').bind(user.id)]);
  return authJSON({ok:true});
 }
 const token=await helpers.createSession(env.DB,user.id);
 return authJSON(publicUser(user,token));
}
