// Covey passkeys for the regional API (layer source; bundled with esbuild into tora-passkeys.mjs).
//
// Desktop cannot use the macOS/Windows passkey UI from Electron, so it hands the ceremony to the
// system browser: Desktop starts a flow, opens https://<api host>/auth/passkeys#flow=…, and polls.
// The browser page runs WebAuthn against RP ID cogniticteam.com and reports back here.
//
// Changes from the retired packages/auth-worker/src/passkeys.js:
//  - RP ID is cogniticteam.com for api.cogniticteam.com and api-global.cogniticteam.com.
//  - Adding a passkey right after sign-in does not ask for the password again: a session issued
//    in the last 30 minutes is enough; older sessions still need the password.
//  - No legacy ohfun.online RP; the page is branded Covey.
//  - No code to compare by eye. After a passkey login the page gets a one-time return code and
//    hands it to Desktop through covey://passkey?flow=…&code=…; poll releases the session only
//    with that code (5 wrong tries fail the flow). Someone who starts a login and sends the link
//    to a victim therefore never receives the victim's session. The page also shows the code so
//    it can be typed in when the covey:// link does not open the app.
import {generateRegistrationOptions,verifyRegistrationResponse,generateAuthenticationOptions,verifyAuthenticationResponse} from '@simplewebauthn/server';
import {authJSON,authError,authLimit,readAuthBody,randomToken,digest} from '../../src/auth-security.js';

const RP_ID='cogniticteam.com';
const PUBLIC_HOSTS=new Set(['api.cogniticteam.com','api-global.cogniticteam.com']);
const FRESH_SESSION_MS=30*60*1000;
const FLOW_MS=5*60*1000;
const MAX_KEYS=10;
const RETURN_ALPHABET='ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const RETURN_TRIES=5;
// 8 symbols of 32 = 40 bits, shown as XXXX-XXXX.
function returnCode(){const bytes=crypto.getRandomValues(new Uint8Array(8));const raw=Array.from(bytes,b=>RETURN_ALPHABET[b&31]).join('');return raw.slice(0,4)+'-'+raw.slice(4);}
const normalizeCode=value=>String(value??'').toUpperCase().replace(/[^A-Z0-9]/g,'');
const returnURL=(flowId,code)=>'covey://passkey?'+new URLSearchParams({flow:flowId,...(code?{code}:{})}).toString();

const encodeBytes=bytes=>btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
const decodeBytes=text=>Uint8Array.from(atob(text.replaceAll('-','+').replaceAll('_','/')),char=>char.charCodeAt(0));
const idValid=id=>typeof id==='string'&&/^[A-Za-z0-9_-]{16,2048}$/.test(id);
const profile=(user,token)=>({token,email:user.email,username:user.username,createdAt:user.created_at,avatar:user.avatar??null});

// Apple's in-app passkey sheet (Covey for Mac) reports the relying party's own https origin.
const appOrigin=rpID=>`https://${rpID}`;

// Public hosts use their own https origin. Anything else (local tests) uses the bindings.
function relyingParty(env,url){
 if(PUBLIC_HOSTS.has(url.hostname))return{origin:`https://${url.hostname}`,rpID:RP_ID};
 const origin=env.PASSKEY_ORIGIN||'',rpID=env.PASSKEY_RP_ID||'';
 try{const parsed=new URL(origin);if(parsed.origin===origin&&rpID&&(parsed.hostname===rpID||parsed.hostname.endsWith('.'+rpID)))return{origin,rpID};}catch{}
 return null;
}

export const isPasskeyPath=path=>path==='/auth/passkeys'||path.startsWith('/auth/passkeys/')||path==='/account/passkeys'||path.startsWith('/account/passkeys/');

async function passwordMatches(env,helpers,userId,password){
 if(!password||password.length>128)return false;
 const row=await env.DB.prepare('SELECT salt,hash FROM users WHERE id=?').bind(userId).first();
 if(!row?.salt||!row?.hash)return false;
 return helpers.timingSafeEqual(await helpers.hashPassword(password,row.salt),row.hash);
}

async function sessionIsFresh(env,request,helpers){
 const auth=request.headers.get('authorization')??'';const token=auth.startsWith('Bearer ')?auth.slice(7).trim():'';
 if(!token)return false;
 const row=await env.DB.prepare('SELECT expires_at FROM sessions WHERE token=?').bind(token).first();
 return !!row&&Number(row.expires_at)>Date.now()+helpers.SESSION_TTL_MS-FRESH_SESSION_MS;
}

export async function handleCoveyPasskeys(request,env,helpers){
 const url=new URL(request.url),path=url.pathname.replace(/\/+$/,''),method=request.method,now=Date.now();
 const rp=relyingParty(env,url);
 if(!rp)return authError('passkey_unavailable','Passkeys are not available on this host',404);
 const {origin,rpID}=rp;
 if(path==='/auth/passkeys'&&method==='GET')return passkeyPage();
 if(path==='/account/passkeys'&&method==='GET'){
  const user=await helpers.userFromRequest(env.DB,request,true);if(!user)return authError('session_expired','请先登录',401);
  const {results}=await env.DB.prepare('SELECT id,label,created_at,last_used_at FROM passkeys WHERE user_id=? ORDER BY created_at').bind(user.id).all();
  return authJSON({passkeys:results});
 }
 if(path.startsWith('/account/passkeys/')&&method==='DELETE'){
  const user=await helpers.userFromRequest(env.DB,request,true);if(!user)return authError('session_expired','请先登录',401);
  const body=await readAuthBody(request);
  if(!await authLimit(env.DB,`passkey-delete:${user.id}`,5,300000))return authError('auth_rate_limited','操作过于频繁，请稍后重试',429);
  if(!await sessionIsFresh(env,request,helpers)&&!await passwordMatches(env,helpers,user.id,String(body.password??'')))return authError('wrong_password','当前密码不正确',403);
  const id=decodeURIComponent(path.slice('/account/passkeys/'.length));
  const row=await env.DB.prepare('DELETE FROM passkeys WHERE id=? AND user_id=? RETURNING id').bind(id,user.id).first();
  return row?authJSON({ok:true}):authError('passkey_not_found','通行密钥不存在',404);
 }
 if(method!=='POST')return authError('method_not_allowed','Method Not Allowed',405);
 const body=await readAuthBody(request);

 if(path==='/auth/passkeys/start'){
  const ip=request.headers.get('cf-connecting-ip')||request.headers.get('x-forwarded-for')?.split(',')[0]?.trim()||'local';
  if(!await authLimit(env.DB,`passkey-start:${ip}`,20))return authError('auth_rate_limited','操作过于频繁，请稍后重试',429);
  const purpose=body.purpose??'login';if(!['login','register'].includes(purpose))return authError('invalid_purpose','请求无效');
  let userId=null;
  if(purpose==='register'){
   const user=await helpers.userFromRequest(env.DB,request,true);if(!user)return authError('session_expired','请先登录',401);
   if(user.banned)return authError('account_banned','账户已被限制',403);
   if(!await authLimit(env.DB,`passkey-register:${user.id}`,5,300000))return authError('auth_rate_limited','操作过于频繁，请稍后重试',429);
   if(!await sessionIsFresh(env,request,helpers)&&!await passwordMatches(env,helpers,user.id,String(body.password??'')))return authError('password_required','请输入当前密码',403);
   const count=await env.DB.prepare('SELECT COUNT(*) AS total FROM passkeys WHERE user_id=?').bind(user.id).first();
   if(Number(count?.total)>=MAX_KEYS)return authError('passkey_limit','最多可添加 10 个通行密钥');
   userId=user.id;
  }
  const id=randomToken(),pollSecret=randomToken(),confirmation='';
  const label=String(body.label||'Passkey').trim().slice(0,60)||'Passkey';
  await env.DB.batch([
   env.DB.prepare('DELETE FROM passkey_challenges WHERE expires_at<=?').bind(now),
   env.DB.prepare('DELETE FROM passkey_handoffs WHERE expires_at<=?').bind(now),
   env.DB.prepare('INSERT INTO passkey_handoffs(id,poll_hash,purpose,user_id,label,confirmation,expires_at) VALUES(?,?,?,?,?,?,?)').bind(id,await digest(pollSecret),purpose,userId,label,confirmation,now+FLOW_MS),
   env.DB.prepare('INSERT INTO passkey_flow_domains(flow_id,rp_id,origin) VALUES(?,?,?)').bind(id,rpID,origin),
  ]);
  const browserURL=new URL('/auth/passkeys',origin);
  browserURL.hash=new URLSearchParams({flow:id,lang:String(body.language||'en').slice(0,20)}).toString();
  return authJSON({id,pollSecret,url:browserURL.href,expiresAt:now+FLOW_MS});
 }
 if(path==='/auth/passkeys/cancel'){
  if(!idValid(body.id)||!idValid(body.pollSecret))return authError('invalid_request','请求无效');
  const hash=await digest(body.pollSecret);
  await env.DB.batch([
   env.DB.prepare("UPDATE passkey_handoffs SET status='canceled' WHERE id=? AND poll_hash=? AND status='pending'").bind(body.id,hash),
   env.DB.prepare("DELETE FROM passkey_challenges WHERE flow_id=? AND EXISTS(SELECT 1 FROM passkey_handoffs WHERE id=? AND poll_hash=? AND status='canceled')").bind(body.id,body.id,hash),
  ]);
  return authJSON({ok:true});
 }
 if(path==='/auth/passkeys/poll'){
  if(!idValid(body.id)||!idValid(body.pollSecret))return authError('invalid_request','请求无效');
  const hash=await digest(body.pollSecret);
  const row=await env.DB.prepare('SELECT status,result FROM passkey_handoffs WHERE id=? AND poll_hash=? AND expires_at>?').bind(body.id,hash,now).first();
  if(!row)return authError('passkey_expired','通行密钥请求已过期，请重新开始',410);
  if(row.status!=='complete')return authJSON({status:['consumed','failed','canceled'].includes(row.status)?row.status:'pending'});
  const stored=row.result?JSON.parse(row.result):{};
  if(stored.returnHash){
   const code=normalizeCode(body.code);
   if(!code)return authJSON({status:'awaiting_code'});
   if(await digest(code)!==stored.returnHash){
    const tries=Number(stored.tries||0)+1;
    await env.DB.prepare(tries>=RETURN_TRIES?"UPDATE passkey_handoffs SET status='failed',result=NULL WHERE id=? AND status='complete'":"UPDATE passkey_handoffs SET result=? WHERE id=? AND status='complete'").bind(...(tries>=RETURN_TRIES?[body.id]:[JSON.stringify({...stored,tries}),body.id])).run();
    return tries>=RETURN_TRIES?authJSON({status:'failed'}):authError('wrong_code','代码不正确',400);
   }
  }
  const completed=await env.DB.prepare("UPDATE passkey_handoffs SET status='consumed',result=NULL WHERE id=? AND poll_hash=? AND expires_at>? AND status='complete' RETURNING id").bind(body.id,hash,now).first();
  if(!completed)return authJSON({status:'consumed'});
  return authJSON({status:'complete',...(stored.payload??stored)});
 }

 // The rest is called by the browser page and is bound to one pending flow.
 const flowId=body.flow;
 if(!idValid(flowId))return authError('invalid_request','请求无效');
 const flow=await env.DB.prepare("SELECT * FROM passkey_handoffs WHERE id=? AND status='pending' AND expires_at>?").bind(flowId,now).first();
 if(!flow)return authError('passkey_expired','通行密钥请求已过期，请重新开始',410);
 const domain=await env.DB.prepare('SELECT rp_id,origin FROM passkey_flow_domains WHERE flow_id=?').bind(flow.id).first();
 if(!domain||domain.rp_id!==rpID||new URL(domain.origin).hostname!==url.hostname)return authError('invalid_origin','验证页面来源不正确',400);
 const keysFor=userId=>env.DB.prepare('SELECT p.id,p.transports FROM passkeys p JOIN passkey_domains d ON d.credential_id=p.id WHERE p.user_id=? AND d.rp_id=?').bind(userId,rpID).all();

 if(path==='/auth/passkeys/options'){
  if(!await authLimit(env.DB,`passkey-options:${flow.id}`,10,300000))return authError('auth_rate_limited','请求过于频繁',429);
  let options;
  if(flow.purpose==='register'){
   const user=await env.DB.prepare('SELECT email,username FROM users WHERE id=?').bind(flow.user_id).first();if(!user)return authError('session_expired','请先登录',401);
   await env.DB.prepare('INSERT OR IGNORE INTO passkey_users(user_id,handle) VALUES(?,?)').bind(flow.user_id,encodeBytes(crypto.getRandomValues(new Uint8Array(32)))).run();
   const owner=await env.DB.prepare('SELECT handle FROM passkey_users WHERE user_id=?').bind(flow.user_id).first();
   const keys=await keysFor(flow.user_id);
   options=await generateRegistrationOptions({rpName:'Covey',rpID,userID:decodeBytes(owner.handle),userName:user.email,userDisplayName:user.username||user.email,attestationType:'none',supportedAlgorithmIDs:[-7,-257],authenticatorSelection:{residentKey:'required',userVerification:'required'},excludeCredentials:keys.results.map(key=>({id:key.id,transports:JSON.parse(key.transports)})),timeout:120000});
  }else{
   options=await generateAuthenticationOptions({rpID,userVerification:'required',timeout:120000});
  }
  const id=randomToken();
  await env.DB.prepare('INSERT INTO passkey_challenges(id,challenge,purpose,user_id,flow_id,rp_id,origin,expires_at) VALUES(?,?,?,?,?,?,?,?)').bind(id,options.challenge,flow.purpose,flow.user_id,flow.id,rpID,domain.origin,Math.min(flow.expires_at,now+120000)).run();
  return authJSON({id,options,purpose:flow.purpose});
 }
 if(path!=='/auth/passkeys/verify')return authError('not_found','Not Found',404);
 if(!idValid(body.id))return authError('invalid_request','请求无效');
 const challenge=await env.DB.prepare('DELETE FROM passkey_challenges WHERE id=? AND flow_id=? AND expires_at>? RETURNING *').bind(body.id,flow.id,now).first();
 if(!challenge)return authError('invalid_challenge','验证请求已失效，请重试');
 let user,result,pendingCredential;
 try{
  if(flow.purpose==='register'){
   const proof=await verifyRegistrationResponse({response:body.response,expectedChallenge:challenge.challenge,expectedOrigin:[domain.origin,appOrigin(rpID)],expectedRPID:rpID,requireUserVerification:true});
   if(!proof.verified||!proof.registrationInfo)throw new Error('unverified');
   pendingCredential={key:proof.registrationInfo.credential,info:proof.registrationInfo};
   result={registered:true};
  }else{
   const key=await env.DB.prepare('SELECT p.*,u.handle FROM passkeys p JOIN passkey_users u ON p.user_id=u.user_id JOIN passkey_domains d ON d.credential_id=p.id WHERE p.id=? AND d.rp_id=?').bind(String(body.response?.id??''),rpID).first();
   const userHandle=body.response?.response?.userHandle;
   if(!key||userHandle!==key.handle)throw new Error('unknown');
   const proof=await verifyAuthenticationResponse({response:body.response,expectedChallenge:challenge.challenge,expectedOrigin:[domain.origin,appOrigin(rpID)],expectedRPID:rpID,requireUserVerification:true,credential:{id:key.id,publicKey:decodeBytes(key.public_key),counter:key.counter,transports:JSON.parse(key.transports)}});
   if(!proof.verified)throw new Error('unverified');
   const updated=await env.DB.prepare('UPDATE passkeys SET counter=?,last_used_at=? WHERE id=? AND counter=? RETURNING id').bind(proof.authenticationInfo.newCounter,new Date().toISOString(),key.id,key.counter).first();
   if(!updated)throw new Error('counter_changed');
   user=await env.DB.prepare('SELECT * FROM users WHERE id=?').bind(key.user_id).first();if(!user)throw new Error('unknown');
  }
 }catch{return authError('passkey_failed','通行密钥验证失败，请重试',400);}
 const claimed=await env.DB.prepare("UPDATE passkey_handoffs SET status='verifying' WHERE id=? AND status='pending' AND expires_at>? RETURNING id").bind(flow.id,Date.now()).first();
 if(!claimed)return authError('invalid_challenge','验证请求已失效，请重试');
 if(pendingCredential){
  const {key,info}=pendingCredential;
  try{
   const inserted=await env.DB.batch([
    env.DB.prepare('INSERT INTO passkeys(id,user_id,public_key,counter,transports,device_type,backed_up,label,created_at) SELECT ?,?,?,?,?,?,?,?,? WHERE (SELECT COUNT(*) FROM passkeys WHERE user_id=?)<?').bind(key.id,flow.user_id,encodeBytes(key.publicKey),key.counter,JSON.stringify(key.transports??[]),info.credentialDeviceType,info.credentialBackedUp?1:0,flow.label,new Date().toISOString(),flow.user_id,MAX_KEYS),
    env.DB.prepare('INSERT INTO passkey_domains(credential_id,rp_id) SELECT id,? FROM passkeys WHERE id=? AND user_id=?').bind(rpID,key.id,flow.user_id),
   ]);
   if(!inserted[0]?.meta?.changes)throw new Error('limit');
  }catch{await env.DB.prepare("UPDATE passkey_handoffs SET status='failed' WHERE id=?").bind(flow.id).run();return authError('passkey_failed','无法添加此通行密钥，请重试');}
 }
 let code=null,stored=result;
 if(user){code=returnCode();stored={returnHash:await digest(normalizeCode(code)),tries:0,payload:profile(user,await helpers.createSession(env.DB,user.id))};}
 await env.DB.prepare("UPDATE passkey_handoffs SET status='complete',result=? WHERE id=? AND status='verifying'").bind(JSON.stringify(stored),flow.id).run();
 return authJSON({verified:true,purpose:flow.purpose,returnURL:returnURL(flow.id,code),...(code?{code}:{})});
}

// Browser page. No account data or flow capability is in the HTML; the flow id stays in the hash.
const PAGE_COPY={
 en:{exists:'This device already has a passkey for this account.',loading:'Getting ready…',loginTitle:'Sign in to Covey',loginBody:'Use the passkey saved on this device, your phone or a security key.',registerTitle:'Add a passkey',registerBody:'Create a passkey for this account. Next time, you can sign in with your fingerprint, face or device passcode.',account:'Account',continue:'Continue with passkey',working:'Waiting for your passkey…',loginDone:'You’re signed in',registerDone:'Passkey added',returning:'Returning to Covey…',open:'Open Covey',codeHint:'If Covey didn’t open, enter this code in Covey:',close:'You can close this tab.',canceled:'The passkey request was canceled.',failed:'We couldn’t verify that passkey.',expired:'This request has expired. Start again in Covey.',unsupported:'This browser doesn’t support passkeys. Open this page in Safari, Chrome or Edge.',retry:'Try again',noKey:'No passkey for Covey was found. Sign in another way, then add one.'},
 zh:{exists:'此设备上已有这个账户的通行密钥。',loading:'正在准备…',loginTitle:'登录 Covey',loginBody:'使用保存在本机、手机或安全密钥上的通行密钥。',registerTitle:'添加通行密钥',registerBody:'为此账户创建通行密钥。以后可以用指纹、面容或设备密码直接登录。',account:'账户',continue:'使用通行密钥继续',working:'正在等待通行密钥…',loginDone:'已登录',registerDone:'通行密钥已添加',returning:'正在返回 Covey…',open:'打开 Covey',codeHint:'如果 Covey 没有打开，请在 Covey 中输入此代码：',close:'现在可以关闭此页面。',canceled:'已取消通行密钥验证。',failed:'无法验证此通行密钥。',expired:'此请求已过期，请回到 Covey 重新开始。',unsupported:'此浏览器不支持通行密钥，请用 Safari、Chrome 或 Edge 打开此页面。',retry:'重试',noKey:'没有找到 Covey 的通行密钥。请先用其他方式登录，再添加通行密钥。'},
 hant:{exists:'此裝置上已有這個帳戶的通行密鑰。',loading:'正在準備…',loginTitle:'登入 Covey',loginBody:'使用儲存在本機、手機或安全密鑰上的通行密鑰。',registerTitle:'新增通行密鑰',registerBody:'為此帳戶建立通行密鑰。以後可以用指紋、面容或裝置密碼直接登入。',account:'帳戶',continue:'使用通行密鑰繼續',working:'正在等待通行密鑰…',loginDone:'已登入',registerDone:'已新增通行密鑰',returning:'正在返回 Covey…',open:'開啟 Covey',codeHint:'如果 Covey 沒有開啟，請在 Covey 中輸入此代碼：',close:'現在可以關閉此頁面。',canceled:'已取消通行密鑰驗證。',failed:'無法驗證此通行密鑰。',expired:'此請求已過期，請回到 Covey 重新開始。',unsupported:'此瀏覽器不支援通行密鑰，請用 Safari、Chrome 或 Edge 開啟此頁面。',retry:'重試',noKey:'沒有找到 Covey 的通行密鑰。請先用其他方式登入，再新增通行密鑰。'},
};
const KEY_ICON='<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="8" cy="15" r="4"/><path d="m10.85 12.15 8.65-8.65"/><path d="m18 5 2 2"/><path d="m15 8 2 2"/></svg>';
const CHECK_ICON='<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 6 9 17l-5-5"/></svg>';

function passkeyPage(){
 const nonce=randomToken();
 const packs=JSON.stringify(PAGE_COPY).replaceAll('<','\\u003c');
 const css=`:root{color-scheme:light dark;--bg:#faf9f5;--card:#fff;--fg:#141413;--muted:#5e5d59;--line:#e8e6dc;--soft:#f0eee6;--button:#141413;--button-text:#faf9f5;--danger:#b53333}@media(prefers-color-scheme:dark){:root{--bg:#1f1e1d;--card:#262624;--fg:#faf9f5;--muted:#b0aea5;--line:#3d3d3a;--soft:#30302e;--button:#faf9f5;--button-text:#141413;--danger:#e07a6e}}*{box-sizing:border-box}html,body{height:100%}body{margin:0;font-family:ui-sans-serif,system-ui,-apple-system,"Segoe UI",sans-serif;background:var(--bg);color:var(--fg);display:flex;flex-direction:column;align-items:center;justify-content:center;padding:32px 20px;-webkit-font-smoothing:antialiased}.brand{font-size:15px;font-weight:600;letter-spacing:.01em;margin-bottom:28px}main{width:100%;max-width:420px;background:var(--card);border:1px solid var(--line);border-radius:16px;padding:36px 32px 32px;text-align:left}.icon{width:44px;height:44px;border-radius:12px;background:var(--soft);display:grid;place-items:center;margin-bottom:20px}h1{font-size:22px;font-weight:600;line-height:1.3;margin:0 0 8px}p{margin:0;line-height:1.6;color:var(--muted);font-size:14.5px}.account{display:flex;justify-content:space-between;gap:12px;margin-top:20px;padding:12px 14px;border:1px solid var(--line);border-radius:10px;font-size:14px}.account span:first-child{color:var(--muted)}.account span:last-child{font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}button,a.button{display:flex;align-items:center;justify-content:center;gap:8px;border:0;width:100%;border-radius:10px;background:var(--button);color:var(--button-text);font:inherit;font-weight:600;font-size:15px;padding:12px;margin-top:24px;cursor:pointer;text-decoration:none}a.button.quiet{background:transparent;color:var(--fg);border:1px solid var(--line);margin-top:12px}button:disabled{opacity:.5;cursor:default}button:focus-visible,a.button:focus-visible{outline:2px solid var(--fg);outline-offset:3px}.status{margin-top:16px;font-size:14px}.status.error{color:var(--danger)}.code{margin-top:20px;padding:16px;border-radius:10px;background:var(--soft);text-align:center}.code p{font-size:13px}.code output{display:block;direction:ltr;margin-top:8px;font:600 26px/1.2 ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:.14em;color:var(--fg);user-select:all}.spinner{width:15px;height:15px;border:2px solid currentColor;border-right-color:transparent;border-radius:50%;animation:spin .8s linear infinite}@keyframes spin{to{transform:rotate(360deg)}}footer{margin-top:20px;font-size:12.5px;color:var(--muted)}[hidden]{display:none!important}@media(max-width:480px){main{padding:28px 22px 24px}}`;
 const html=`<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>Covey</title><style nonce="${nonce}">${css}</style></head><body><div class="brand">Covey</div><main aria-live="polite"><div class="icon" id="icon">${KEY_ICON}</div><h1 id="title"></h1><p id="body"></p><div class="account" id="account" hidden><span id="accountLabel"></span><span id="accountName" dir="auto"></span></div><div class="code" id="codeBox" hidden><p id="codeHint"></p><output id="code"></output></div><p class="status" id="status" role="status"></p><button id="go" type="button" hidden></button><a class="button quiet" id="open" hidden></a></main><footer id="footer"></footer><script nonce="${nonce}">
const packs=${packs};const params=new URLSearchParams(location.hash.slice(1));const flow=params.get('flow')||'';const lang=(params.get('lang')||navigator.language||'en').toLowerCase();history.replaceState(null,'',location.pathname);
const t=/^zh-(hk|tw|mo|hant)/.test(lang)?packs.hant:lang.startsWith('zh')?packs.zh:packs.en;document.documentElement.lang=lang;
const $=id=>document.getElementById(id);const icon=$('icon'),title=$('title'),body=$('body'),status=$('status'),go=$('go'),open=$('open');
const CHECK=${JSON.stringify(CHECK_ICON)};
const decode=v=>Uint8Array.from(atob(v.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));const encode=b=>btoa(String.fromCharCode(...new Uint8Array(b))).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
async function api(path,data){const r=await fetch(path,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(data)});const b=await r.json().catch(()=>({}));if(!r.ok){const e=Error(b.code||'failed');e.code=b.code;throw e;}return b;}
function say(text,error=false){status.textContent=text||'';status.className='status'+(error?' error':'');}
function busy(on){go.disabled=on;go.innerHTML=on?'<span class="spinner" aria-hidden="true"></span>':'';go.append(on?t.working:t.continue);}
let challenge;
async function prepare(){
 if(!window.PublicKeyCredential||!navigator.credentials){title.textContent=t.loginTitle;say(t.unsupported,true);return;}
 try{challenge=await api('/auth/passkeys/options',{flow});}
 catch(e){title.textContent=t.loginTitle;say(e.code==='passkey_expired'?t.expired:t.failed,true);return;}
 const register=challenge.purpose==='register';
 title.textContent=register?t.registerTitle:t.loginTitle;body.textContent=register?t.registerBody:t.loginBody;
 if(register&&challenge.options.user?.name){$('accountLabel').textContent=t.account;$('accountName').textContent=challenge.options.user.name;$('account').hidden=false;}
 say('');busy(false);go.hidden=false;go.focus();
}
function finished(result){
 const register=challenge.purpose==='register';
 icon.innerHTML=CHECK;title.textContent=register?t.registerDone:t.loginDone;body.textContent=t.returning;
 $('account').hidden=true;go.hidden=true;say('');
 if(result.code){$('codeHint').textContent=t.codeHint;$('code').textContent=result.code;$('codeBox').hidden=false;}
 open.textContent=t.open;open.href=result.returnURL;open.hidden=false;$('footer').textContent=t.close;
 location.href=result.returnURL;
}
go.addEventListener('click',async()=>{busy(true);say('');try{
 const pk={...challenge.options,challenge:decode(challenge.options.challenge)};let cred;
 if(challenge.purpose==='register'){pk.user={...pk.user,id:decode(pk.user.id)};pk.excludeCredentials=pk.excludeCredentials?.map(k=>({...k,id:decode(k.id)}));cred=await navigator.credentials.create({publicKey:pk});}
 else{pk.allowCredentials=pk.allowCredentials?.map(k=>({...k,id:decode(k.id)}));cred=await navigator.credentials.get({publicKey:pk});}
 if(!cred)throw Error('canceled');const r=cred.response;
 const proof={id:cred.id,rawId:encode(cred.rawId),type:cred.type,clientExtensionResults:cred.getClientExtensionResults(),response:challenge.purpose==='register'?{clientDataJSON:encode(r.clientDataJSON),attestationObject:encode(r.attestationObject),transports:r.getTransports?.()||[]}:{clientDataJSON:encode(r.clientDataJSON),authenticatorData:encode(r.authenticatorData),signature:encode(r.signature),userHandle:r.userHandle?encode(r.userHandle):null}};
 finished(await api('/auth/passkeys/verify',{flow,id:challenge.id,response:proof}));
}catch(e){
 busy(false);go.lastChild.textContent=t.retry;
 say(e.name==='NotAllowedError'?t.canceled:e.name==='InvalidStateError'?t.exists:e.code==='passkey_failed'&&challenge.purpose==='login'?t.noKey:e.code==='passkey_expired'?t.expired:t.failed,e.name!=='NotAllowedError');
 try{challenge=await api('/auth/passkeys/options',{flow});}catch{go.hidden=true;}
}});
title.textContent=t.loginTitle;say(t.loading);prepare();
</script></body></html>`;
 return new Response(html,{headers:{'content-type':'text/html; charset=utf-8','cache-control':'no-store','referrer-policy':'no-referrer','x-content-type-options':'nosniff','content-security-policy':`default-src 'none'; style-src 'nonce-${nonce}'; script-src 'nonce-${nonce}'; img-src data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`}});
}
