import {after,test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {pbkdf2Sync} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {registerHooks} from 'node:module';
import {handleAuthEmail} from '../src/auth-email-flows.js';
import {digest} from '../src/auth-security.js';

// Exercise the real Worker with Wrangler's text imports, never a deployed service.
const textImports=registerHooks({load(url,context,next){
 if(/\.(html|sql)$/.test(url))return{format:'module',shortCircuit:true,source:`export default ${JSON.stringify(readFileSync(new URL(url),'utf8'))}`};
 return next(url,context);
}});
after(()=>textImports.deregister());

function emptyDatabase(){
 const sqlite=new DatabaseSync(':memory:');
 const DB={prepare(sql){const statement=args=>({bind:(...values)=>statement(values),first:async()=>sqlite.prepare(sql).get(...args)||null,all:async()=>({results:sqlite.prepare(sql).all(...args)}),run:async()=>{const result=sqlite.prepare(sql).run(...args);return{meta:{last_row_id:Number(result.lastInsertRowid),changes:result.changes}};}});return statement([]);},exec:async sql=>sqlite.exec(sql),batch:async statements=>{sqlite.exec('BEGIN');try{const result=[];for(const item of statements)result.push(await item.run());sqlite.exec('COMMIT');return result;}catch(error){sqlite.exec('ROLLBACK');throw error;}}};
 return{sqlite,DB};
}
function database(){
 const fixture=emptyDatabase(),{sqlite}=fixture;
 sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY,email TEXT UNIQUE,username TEXT UNIQUE,salt TEXT,hash TEXT,created_at TEXT,avatar TEXT);CREATE TABLE sessions(token TEXT PRIMARY KEY,user_id INTEGER,expires_at INTEGER);CREATE TABLE verification_codes(email TEXT PRIMARY KEY,code TEXT,expires_at INTEGER,sent_at INTEGER,attempts INTEGER NOT NULL DEFAULT 0);');
 sqlite.exec(readFileSync(new URL('../migrations/0013_auth_passkeys.sql',import.meta.url),'utf8'));
 sqlite.prepare("INSERT INTO users(id,email,username,salt,hash,created_at) VALUES(1,'one@fixture.invalid','one','salt','hash','2026-10-11'),(2,'two@fixture.invalid','two','salt','hash','2026-10-11')").run();
 return fixture;
}
const origin='https://api.cogniticteam.com';
const request=(path,body,token='',ip='192.0.2.1')=>new Request(origin+path,{method:'POST',headers:{'content-type':'application/json','cf-connecting-ip':ip,...(token?{authorization:'Bearer '+token}:{})},body:JSON.stringify(body)});
const salt='0102030405060708090a0b0c0d0e0f10',password='correct-fixture-password';
const hash=pbkdf2Sync(password,Buffer.from(salt,'hex'),100000,32,'sha256').toString('hex');
let workerId=0;
async function workerFixture(t){
 const fixture=emptyDatabase();t.after(()=>fixture.sqlite.close());
 const entry=process.env.TORA_AUTH_WORKER_ENTRY||'../src/index.js';
 const{default:worker}=await import(`${entry}?auth-contract-${++workerId}`);
 const env={DB:fixture.DB,TURNSTILE_SECRET:'fixture-only-secret',TURNSTILE_HOSTNAMES:'api.cogniticteam.com'};
 const ctx={waitUntil(promise){promise.catch(()=>{});}};
 const health=await worker.fetch(new Request(origin+'/health'),env,ctx);
 assert.equal(health.status,200,await health.clone().text());
 const call=(path,body,token='',ip)=>worker.fetch(request(path,body,token,ip),env,ctx);
 const get=(path,token='')=>worker.fetch(new Request(origin+path,{headers:token?{authorization:'Bearer '+token}:{}}),env,ctx);
 return{...fixture,worker,env,ctx,call,get};
}

test('real direct-DeepSeek route provisions the official key only for a valid unbanned Covey session',async t=>{
 const {sqlite,env,get}=await workerFixture(t);
 env.DEEPSEEK_API_KEY='official-direct-route-fixture';
 addUser(sqlite);
 sqlite.prepare('INSERT INTO sessions(token,user_id,expires_at) VALUES(?,?,?)').run('valid-direct-fixture',1,Date.now()+60000);
 assert.equal((await get('/tochat/deepseek/direct')).status,401);
 const accepted=await get('/tochat/deepseek/direct','valid-direct-fixture');
 assert.equal(accepted.status,200);
 assert.match(accepted.headers.get('cache-control'),/no-store/);
 assert.equal((await accepted.json()).api_key,env.DEEPSEEK_API_KEY);
 sqlite.prepare('UPDATE users SET banned=1 WHERE id=1').run();
 assert.equal((await get('/tochat/deepseek/direct','valid-direct-fixture')).status,403);
 sqlite.prepare('UPDATE sessions SET expires_at=0 WHERE token=?').run('valid-direct-fixture');
 assert.equal((await get('/tochat/deepseek/direct','valid-direct-fixture')).status,401);
});
function addUser(sqlite,id=1,email='one@fixture.invalid',username='one'){
 sqlite.prepare('INSERT INTO users(id,email,username,salt,hash,created_at) VALUES(?,?,?,?,?,?)').run(id,email,username,salt,hash,'2026-11-01T00:00:00Z');
}
function addLegacyCode(sqlite,email,code='123456'){
 sqlite.prepare('INSERT OR REPLACE INTO verification_codes(email,code,expires_at,sent_at,attempts) VALUES(?,?,?,?,0)').run(email,code,Date.now()+600000,Date.now());
}
async function addCode(sqlite,email,purpose,code='123456',userId=1){
 sqlite.prepare('INSERT OR REPLACE INTO auth_email_codes(email,user_id,purpose,code_hash,expires_at,sent_at) VALUES(?,?,?,?,?,?)').run(email,userId,purpose,await digest(`${purpose}:${email}:${code}`),Date.now()+600000,Date.now());
}

test('Real Worker retires every Passkey route on both origins, without deleting credentials, old sessions or completed handoffs',async t=>{
 const{sqlite,worker,env,ctx,get}=await workerFixture(t);addUser(sqlite);
 sqlite.prepare('INSERT INTO sessions(token,user_id,expires_at) VALUES(?,?,?)').run('existing-session',1,Date.now()+600000);
 sqlite.exec("INSERT INTO passkey_users VALUES(1,'existing-user-handle');INSERT INTO passkeys(id,user_id,public_key,counter,transports,device_type,backed_up,label,created_at) VALUES('existing-credential',1,'existing-public-key',7,'[]','singleDevice',0,'Existing','2026-10-01');INSERT INTO passkey_domains VALUES('existing-credential','ohfun.online');");
 sqlite.prepare("INSERT INTO passkey_handoffs(id,poll_hash,purpose,user_id,label,confirmation,expires_at,status,result) VALUES(?,?,?,?,?,?,?,'complete',?)").run('a'.repeat(64),await digest('b'.repeat(64)),'login',1,'Existing','123456',Date.now()+300000,JSON.stringify({token:'existing-session',email:'one@fixture.invalid'}));
 const before=sqlite.prepare('SELECT * FROM passkeys').all();
 for(const host of [origin,'https://tora.ohfun.online'])for(const [path,method] of [
  ['/auth/passkeys','GET'],['/auth/passkeys/start','POST'],['/auth/passkeys/options','POST'],
  ['/auth/passkeys/verify','POST'],['/auth/passkeys/poll','POST'],['/auth/passkeys/cancel','POST'],
  ['/auth/passkeys/start/','POST'],['/account/passkeys','GET'],['/account/passkeys/existing-credential','DELETE'],
 ])for(const token of ['', 'existing-session']){
  const response=await worker.fetch(new Request(host+path,{method,headers:{'content-type':'application/json',...(token?{authorization:'Bearer '+token}:{})},...(method==='GET'?{}:{body:JSON.stringify({purpose:'register',password,id:'a'.repeat(64),flow:'a'.repeat(64),pollSecret:'b'.repeat(64),response:{id:'existing-credential'}})})}),env,ctx);
  assert.equal(response.status,404,`${method} ${host}${path} ${!!token}`);
  assert.ok(!(await response.text()).includes('existing-session'));
 }
 assert.deepEqual(sqlite.prepare('SELECT * FROM passkeys').all(),before);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM passkey_users').get().n,1);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM passkey_domains').get().n,1);
 assert.equal(sqlite.prepare('SELECT status FROM passkey_handoffs').get().status,'complete');
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,1);
 assert.equal((await get('/auth/me')).status,401);
 assert.equal((await get('/auth/me','invalid-session')).status,401);
 assert.equal((await get('/auth/me','existing-session')).status,200);
});

test('Password/email login and both signup contracts work without Captcha and never grant free_trial proof',async t=>{
 const{sqlite,call,get}=await workerFixture(t);addUser(sqlite);
 t.mock.method(globalThis,'fetch',async()=>{throw Error('No verification, mail or model request is permitted');});
 const results=[];
 const login=await call('/auth/login',{account:'ONE@FIXTURE.INVALID',password});
 assert.equal(login.status,200,await login.clone().text());results.push(await login.json());
 await addCode(sqlite,'one@fixture.invalid','login');
 const emailLogin=await call('/auth/email-login',{email:'one@fixture.invalid',code:'123456'});
 assert.equal(emailLogin.status,200);results.push(await emailLogin.json());
 for(const [path,email,username] of [['/auth/signup','new@fixture.invalid','modern-user'],['/auth/register','legacy@fixture.invalid','legacy-user']]){
  if(path==='/auth/register')addLegacyCode(sqlite,email);else await addCode(sqlite,email,'signup','123456',null);
  const registered=await call(path,{email,username,password,code:'123456','cf-turnstile-response':'not-a-proof'});
  assert.equal(registered.status,200,await registered.clone().text());
  const profile=await registered.json();assert.equal(profile.username,username);results.push(profile);
 }
 for(const profile of results){
  assert.match(profile.token,/^[a-f0-9]{96}$/);
  const response=await get('/auth/human-verification',profile.token);
  assert.equal(response.status,200);
  assert.deepEqual(await response.json(),{required:true,verified:false,expiresAt:null});
 }
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM human_verification_sessions').get().n,0);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,4);
});

test('Email code purposes are isolated, replay/guessing are rejected and password reset revokes existing sessions',async t=>{
 const{sqlite,DB}=database();t.after(()=>sqlite.close());const env={DB},email='one@fixture.invalid';
 const add=(purpose,code='123456')=>addCode(sqlite,email,purpose,code);
 let sessions=0;
 const service={makeSalt:async()=> 'new-salt',hashPassword:async value=>'hashed:'+value,createSession:async(db,id,humanVerified)=>{assert.notEqual(humanVerified,true);const token='new-session-'+(++sessions);await db.prepare('INSERT INTO sessions(token,user_id,expires_at) VALUES(?,?,?)').bind(token,id,Date.now()+60000).run();return token;},sendWelcomeEmail:async()=>{}};
 const call=(path,body)=>handleAuthEmail(request(path,body),env,path,service);
 await add('signup');assert.equal((await call('/auth/email-login',{email,code:'123456'})).status,400);
 await add('login');assert.equal((await call('/auth/email-login',{email:email.toUpperCase(),code:'123456'})).status,200);assert.equal((await call('/auth/email-login',{email,code:'123456'})).status,400);
 await add('login');for(let i=0;i<5;i++)assert.equal((await call('/auth/email-login',{email,code:'000000'})).status,400);assert.equal((await call('/auth/email-login',{email,code:'123456'})).status,400);
 await add('login');const guesses=await Promise.all(Array.from({length:8},()=>call('/auth/email-login',{email,code:'000000'})));assert.ok(guesses.every(response=>response.status===400));assert.equal(sqlite.prepare("SELECT attempts FROM auth_email_codes WHERE email=? AND purpose='login'").get(email).attempts,5);assert.equal((await call('/auth/email-login',{email,code:'123456'})).status,400);
 await add('login');sqlite.prepare("UPDATE auth_email_codes SET expires_at=? WHERE purpose='login'").run(Date.now()-1);assert.equal((await call('/auth/email-login',{email,code:'123456'})).status,400);
 await add('reset');const proof=await(await call('/auth/reset-verify',{email,code:'123456'})).json();assert.match(proof.resetToken,/^[a-f0-9]{64}$/);
 const reset=sqlite.prepare('SELECT * FROM auth_password_resets').get();assert.notEqual(reset.token_hash,proof.resetToken);assert.ok(reset.expires_at>Date.now()+299000&&reset.expires_at<=Date.now()+300000);
 assert.equal((await call('/auth/reset-password',{email:'two@fixture.invalid',password:'new-password',resetToken:proof.resetToken})).status,400);
 assert.equal((await call('/auth/reset-password',{email,password:'short',resetToken:proof.resetToken})).status,400);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM auth_password_resets').get().n,1);
 assert.equal((await call('/auth/reset-password',{email,password:'new-password',resetToken:proof.resetToken})).status,200);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,0);assert.equal(sqlite.prepare('SELECT hash FROM users WHERE id=1').get().hash,'hashed:new-password');
 assert.equal((await call('/auth/reset-password',{email,password:'another-password',resetToken:proof.resetToken})).status,400);
 await add('reset');const expired=await(await call('/auth/reset-verify',{email,code:'123456'})).json();sqlite.exec('UPDATE auth_password_resets SET expires_at=0');
 assert.equal((await call('/auth/reset-password',{email,password:'another-password',resetToken:expired.resetToken})).status,400);
});

test('An email code is bound to the original account even if the address moves to another user',async t=>{
 const{sqlite,DB}=database();t.after(()=>sqlite.close());const email='one@fixture.invalid';
 await addCode(sqlite,email,'login');
 sqlite.prepare("UPDATE users SET email='changed@fixture.invalid' WHERE id=1").run();sqlite.prepare('UPDATE users SET email=? WHERE id=2').run(email);
 const result=await handleAuthEmail(request('/auth/email-login',{email,code:'123456'}),{DB},'/auth/email-login',{createSession:()=>{throw Error('Must never create a session for the new owner');}});
 assert.equal(result.status,400);
});

test('Login/signup dispatch needs no Captcha, keeps hashed codes and preserves the previous issuance on a failed resend',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{sqlite,env,call}=await workerFixture(t);addUser(sqlite);env.RESEND_API_KEY='fixture-mail-only';
 let sends=0,succeed=true;
 t.mock.method(globalThis,'fetch',async(url)=>{assert.equal(url,'https://api.resend.com/emails');sends++;return new Response('{}',{status:succeed?200:502});});
 const send=(email,purpose)=>call('/auth/email-code',{email,purpose});
 assert.equal((await send('one@fixture.invalid','login')).status,200);
 const row=sqlite.prepare("SELECT * FROM auth_email_codes WHERE purpose='login'").get();assert.equal(row.user_id,1);assert.match(row.code_hash,/^[0-9a-f]{64}$/);assert.equal(row.expires_at-row.sent_at,600000);
 assert.equal((await send('one@fixture.invalid','login')).status,429);assert.equal(sends,1);
 now+=60001;sqlite.exec('UPDATE auth_email_codes SET attempts=2');const before=sqlite.prepare('SELECT * FROM auth_email_codes').get();succeed=false;
 assert.equal((await send('one@fixture.invalid','login')).status,502);assert.deepEqual(sqlite.prepare('SELECT * FROM auth_email_codes').get(),before);
 succeed=true;assert.equal((await send('one@fixture.invalid','login')).status,200);assert.equal(sqlite.prepare('SELECT attempts FROM auth_email_codes').get().attempts,0);assert.equal(sends,3);
 assert.equal((await send('unknown@fixture.invalid','login')).status,200);assert.equal(sends,3);
 assert.equal(sqlite.prepare("SELECT COUNT(*) n FROM auth_email_codes WHERE email='unknown@fixture.invalid'").get().n,0);
 assert.equal((await send('modern@fixture.invalid','signup')).status,200);assert.equal(sends,4);
});

test('Legacy dispatch keeps its original pool and in-flight codes, and delivery failure never replaces a valid code',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{sqlite,env,call}=await workerFixture(t);addUser(sqlite);env.RESEND_API_KEY='fixture-mail-only';
 let succeed=false,finishSend,notifySend,defer=false;
 t.mock.method(globalThis,'fetch',async(url)=>{
  assert.equal(url,'https://api.resend.com/emails');
  if(defer){notifySend();return new Promise(resolve=>{finishSend=resolve;});}
  return new Response('{}',{status:succeed?200:502});
 });
 const email='legacy@fixture.invalid';addLegacyCode(sqlite,email);sqlite.prepare('UPDATE verification_codes SET sent_at=?,attempts=2 WHERE email=?').run(now-60001,email);
 const before=sqlite.prepare('SELECT * FROM verification_codes WHERE email=?').get(email);
 assert.equal((await call('/auth/code',{email})).status,502);assert.deepEqual(sqlite.prepare('SELECT * FROM verification_codes WHERE email=?').get(email),before);
 env.RESEND_API_KEY=undefined;
 assert.equal((await call('/auth/signup',{email,username:'legacy-test',password,code:'123456'})).status,400);
 assert.equal((await call('/auth/email-login',{email,code:'123456'})).status,400);
 assert.equal((await call('/auth/reset-verify',{email,code:'123456'})).status,400);
 const registered=await call('/auth/register',{email,username:'legacy-user',password,code:'123456'});assert.equal(registered.status,200,await registered.clone().text());
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM verification_codes WHERE email=?').get(email).n,0);
 const modern='modern@fixture.invalid';await addCode(sqlite,modern,'signup','654321',null);
 assert.equal((await call('/auth/register',{email:modern,username:'modern-user',password,code:'654321'})).status,400);
 assert.equal((await call('/auth/signup',{email:modern,username:'modern-user',password,code:'654321'})).status,200);
 sqlite.prepare('INSERT INTO sessions VALUES(?,?,?)').run('change-session',1,now+600000);
 addLegacyCode(sqlite,'changed@fixture.invalid');
 assert.equal((await call('/auth/email',{newEmail:'changed@fixture.invalid',currentPassword:password,code:'123456'},'change-session')).status,200);
 assert.equal(sqlite.prepare('SELECT email FROM users WHERE id=1').get().email,'changed@fixture.invalid');
 env.RESEND_API_KEY='fixture-mail-only';succeed=true;const pendingEmail='pending@fixture.invalid';
 assert.equal((await call('/auth/code',{email:pendingEmail})).status,200);
 const pendingBefore=sqlite.prepare('SELECT * FROM verification_codes WHERE email=?').get(pendingEmail);assert.equal(pendingBefore.expires_at-pendingBefore.sent_at,600000);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM auth_email_codes WHERE email=?').get(pendingEmail).n,0);
 now+=60001;defer=true;const started=new Promise(resolve=>{notifySend=resolve;});const first=call('/auth/code',{email:pendingEmail});await started;
 assert.equal((await call('/auth/code',{email:pendingEmail})).status,429);
 finishSend(new Response('{}',{status:502}));assert.equal((await first).status,502);
 assert.deepEqual(sqlite.prepare('SELECT * FROM verification_codes WHERE email=?').get(pendingEmail),pendingBefore);
});

test('Login and deletion codes can keep sending throughout the hour at the resend interval',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{sqlite,env,call}=await workerFixture(t);addUser(sqlite);env.RESEND_API_KEY='fixture-mail-only';
 sqlite.prepare('INSERT INTO sessions VALUES(?,?,?)').run('deletion-fixture-session',1,now+3600000);
 let sends=0;
 t.mock.method(globalThis,'fetch',async url=>{assert.equal(url,'https://api.resend.com/emails');sends++;return Response.json({});});
 const body={email:'one@fixture.invalid',purpose:'login'};
 const send=()=>call('/auth/email-code',body);
 assert.equal((await send()).status,200);
 for(let attempt=0;attempt<7;attempt++){
  const response=await send();
  assert.equal(response.status,429);
  assert.equal((await response.json()).code,'email_cooldown');
 }
 assert.equal(sends,1);
 for(let delivery=2;delivery<=45;delivery++){
  now+=60001;
  const response=delivery%2===0?await send():await call('/account/deletion/code',{},'deletion-fixture-session');
  assert.equal(response.status,200,await response.clone().text());
 }
 assert.ok(now<1800000000000+3600000);
 assert.equal(sends,45);
});

test('Legacy and current signup dispatch share the resend interval and keep separate code pools',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{sqlite,env,call}=await workerFixture(t);env.RESEND_API_KEY='fixture-mail-only';let sends=0;
 t.mock.method(globalThis,'fetch',async url=>{assert.equal(url,'https://api.resend.com/emails');sends++;return Response.json({});});
 const email='bounded@fixture.invalid';
 for(let i=0;i<8;i++){
  const path=i%2?'/auth/email-code':'/auth/code';
  assert.equal((await call(path,{email,purpose:'signup'},'',`192.0.2.${i+10}`)).status,200);
  if(i===0){
   assert.equal((await call('/auth/email-code',{email,purpose:'signup'})).status,429);
   assert.equal((await call('/auth/code',{email})).status,429);
  }
  now+=60001;
 }
 assert.equal(sends,8);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM verification_codes WHERE email=?').get(email).n,1);
 assert.equal(sqlite.prepare("SELECT COUNT(*) n FROM auth_email_codes WHERE email=? AND purpose='signup'").get(email).n,1);
});

test('Outbound mail pacing resets each second and a paced request can retry',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{env,call}=await workerFixture(t);env.RESEND_API_KEY='fixture-mail-only';
 let sends=0;
 t.mock.method(globalThis,'fetch',async url=>{assert.equal(url,'https://api.resend.com/emails');sends++;return Response.json({});});
 for(let index=0;index<4;index++){
  assert.equal((await call('/auth/email-code',{email:`signup-${index}@fixture.invalid`,purpose:'signup'})).status,200);
 }
 const body={email:'paced@fixture.invalid',purpose:'signup'};
 const busy=await call('/auth/email-code',body);
 assert.equal(busy.status,429);
 assert.equal((await busy.json()).code,'email_dispatch_busy');
 now+=1000;
 assert.equal((await call('/auth/email-code',body)).status,200);
 assert.equal(sends,5);
});

test('Reset dispatch still requires a login-action proof and reset never reuses it as free_trial proof',async t=>{
 const{sqlite,env,call,get}=await workerFixture(t);addUser(sqlite);env.RESEND_API_KEY='fixture-mail-only';
 let verificationCalls=0,sends=0,resetCode;
 t.mock.method(globalThis,'fetch',async(url,init)=>{
  if(url==='https://challenges.cloudflare.com/turnstile/v0/siteverify'){
   verificationCalls++;const proof=init.body.get('response');
   return Response.json({success:proof!=='invalid',action:proof==='reset-proof'?'login':'free_trial',hostname:'api.cogniticteam.com'});
  }
  assert.equal(url,'https://api.resend.com/emails');sends++;resetCode=JSON.parse(init.body).subject.match(/\d{6}/)[0];return Response.json({});
 });
 const email='one@fixture.invalid';
 for(const proof of [undefined,'invalid','trial-proof']){
  const denied=await call('/auth/email-code',{email,purpose:'reset','cf-turnstile-response':proof});assert.equal(denied.status,403);
 }
 assert.equal(sends,0);
 assert.equal((await call('/auth/email-code',{email,purpose:'reset','cf-turnstile-response':'reset-proof'})).status,200);assert.equal(sends,1);assert.equal(verificationCalls,3);
 sqlite.prepare('INSERT INTO sessions VALUES(?,?,?)').run('old-session',1,Date.now()+600000);
 const verified=await call('/auth/reset-verify',{email,code:resetCode});assert.equal(verified.status,200);const{resetToken}=await verified.json();
 assert.equal((await call('/auth/reset-password',{email,password:'changed-password',resetToken})).status,200);
 assert.equal((await get('/auth/me','old-session')).status,401);
 const login=await call('/auth/login',{account:email,password:'changed-password'});assert.equal(login.status,200);const profile=await login.json();
 assert.equal((await(await get('/auth/human-verification',profile.token)).json()).verified,false);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM human_verification_sessions').get().n,0);
 assert.equal((await call('/auth/human-verification',{'cf-turnstile-response':'reset-proof'},profile.token)).status,403);
 assert.equal((await call('/auth/human-verification',{'cf-turnstile-response':'trial-proof'},profile.token)).status,200);
 assert.equal((await(await get('/auth/human-verification',profile.token)).json()).verified,true);
});

test('Signup validates input before consuming the intended pool; both pools atomically reject five guesses and replays',async t=>{
 const{sqlite,call}=await workerFixture(t);addUser(sqlite);const email='new@fixture.invalid';
 await addCode(sqlite,email,'signup','123456',null);addLegacyCode(sqlite,email);
 for(const path of ['/auth/signup','/auth/register']){
  for(const input of [
   {email:'not-an-email',username:'new-user',password},
   {email,username:'new-user',password:'short'},
   {email,password},
   {email,username:'   ',password},
   {email,username:'!',password},
   {email,username:'one',password},
  ]){
   assert.ok([400,409].includes((await call(path,{...input,code:'123456'})).status));
  }
  const table=path==='/auth/signup'?'auth_email_codes':'verification_codes';
  assert.equal(sqlite.prepare(`SELECT attempts FROM ${table} WHERE email=?`).get(email).attempts,0);
  assert.equal((await call(path,{email:'one@fixture.invalid',username:'another-user',password,code:'123456'})).status,409);
  const guesses=await Promise.all(Array.from({length:8},()=>call(path,{email,username:'new-user',password,code:'000000'})));
  assert.ok(guesses.every(response=>response.status===400));
  assert.equal((await call(path,{email,username:'new-user',password,code:'123456'})).status,400);
 }
 assert.equal(sqlite.prepare('SELECT attempts FROM auth_email_codes WHERE email=?').get(email).attempts,5);
 assert.equal(sqlite.prepare('SELECT attempts FROM verification_codes WHERE email=?').get(email).attempts,5);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM users').get().n,1);
 await addCode(sqlite,email,'signup','123456',null);
 const concurrent=await Promise.all(Array.from({length:2},()=>call('/auth/signup',{email,username:'new-user',password,code:'123456'})));
 assert.equal(concurrent.filter(result=>result.status===200).length,1);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,1);
 assert.notEqual((await call('/auth/signup',{email,username:'new-user',password,code:'123456'})).status,200);
});

test('Password lock is atomic, shared by username and canonical email, lasts five minutes, and rejects oversized input before hashing',async t=>{
 const{sqlite,call}=await workerFixture(t);addUser(sqlite);
 assert.equal((await call('/auth/login',{account:'one',password:'x'.repeat(129)})).status,400);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM login_attempts').get().n,0);
 for(const account of ['ONE@FIXTURE.INVALID','one','One@Fixture.Invalid','one','one@fixture.invalid']){
  assert.equal((await call('/auth/login',{account,password:'wrong-password'})).status,401);
 }
 const row=sqlite.prepare('SELECT * FROM login_attempts').get();assert.equal(row.fails,5);assert.ok(row.locked_until>Date.now()+299000&&row.locked_until<=Date.now()+300000);
 for(const account of ['one','ONE@FIXTURE.INVALID'])assert.equal((await call('/auth/login',{account,password},'',crypto.randomUUID())).status,429);
 sqlite.exec('UPDATE login_attempts SET locked_until=1');
 assert.equal((await call('/auth/login',{account:'one',password:'wrong-password'})).status,401);
 const after=sqlite.prepare('SELECT * FROM login_attempts').get();assert.equal(after.fails,1);assert.equal(after.locked_until,0);
 assert.equal((await call('/auth/login',{account:'one',password})).status,200);assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM login_attempts').get().n,0);
 const failures=await Promise.all(Array.from({length:5},()=>call('/auth/login',{account:'one',password:'wrong-password'})));
 assert.equal(failures.filter(response=>response.status===401).length,5);
 assert.equal(sqlite.prepare('SELECT fails FROM login_attempts').get().fails,5);
 assert.equal((await call('/auth/login',{account:'one',password})).status,429);
});

test('Independent IP and mailbox/account limits still apply without any Captcha or mail/model calls',async t=>{
 const{sqlite,call}=await workerFixture(t);addUser(sqlite);
 t.mock.method(globalThis,'fetch',async()=>{throw Error('No external calls are permitted');});
 for(let i=0;i<40;i++)assert.equal((await call('/auth/email-login',{email:`missing-${i}@fixture.invalid`,code:'000000'},'','192.0.2.20')).status,400);
 assert.equal((await call('/auth/login',{account:'one',password},'','192.0.2.20')).status,429);
 assert.equal((await call('/auth/code',{email:'ip-limited@fixture.invalid'},'','192.0.2.20')).status,503);
 for(let i=0;i<40;i++)assert.equal((await call('/auth/email-login',{email:'one@fixture.invalid',code:'000000'},'',`198.51.100.${i}`)).status,400);
 assert.equal((await call('/auth/email-login',{email:'ONE@FIXTURE.INVALID',code:'000000'},'','198.51.100.100')).status,429);
 assert.equal((await call('/auth/login',{account:'one',password},'','198.51.100.101')).status,429);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,0);
});

test('Anonymous account lookups use a separate IP budget and cannot exhaust a victim login/reset budget',async t=>{
 const{sqlite,env,call}=await workerFixture(t);addUser(sqlite);env.RESEND_API_KEY='fixture-mail-only';
 t.mock.method(globalThis,'fetch',async(url)=>{
  if(url==='https://challenges.cloudflare.com/turnstile/v0/siteverify')return Response.json({success:true,action:'login',hostname:'api.cogniticteam.com'});
  assert.equal(url,'https://api.resend.com/emails');return Response.json({});
 });
 for(let i=0;i<40;i++)assert.equal((await call('/auth/check',{account:'one'},'','192.0.2.200')).status,200);
 assert.equal((await call('/auth/check',{account:'one'},'','192.0.2.200')).status,429);
 assert.equal((await call('/auth/login',{account:'one',password},'','198.51.100.200')).status,200);
 assert.equal((await call('/auth/email-code',{email:'one@fixture.invalid',purpose:'reset','cf-turnstile-response':'fixture-reset-proof'},'','198.51.100.201')).status,200);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM login_attempts').get().n,0);
});

test('Canonical password login still respects a pre-existing username-keyed five-minute lock',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{sqlite,call}=await workerFixture(t);addUser(sqlite);
 sqlite.prepare('INSERT INTO login_attempts(account,fails,locked_until) VALUES(?,?,?)').run('one',5,now+300000);
 for(const account of ['one','ONE@FIXTURE.INVALID'])assert.equal((await call('/auth/login',{account,password})).status,429);
 assert.equal(sqlite.prepare('SELECT locked_until FROM login_attempts WHERE account=?').get('one').locked_until,now+300000);
 now+=300001;assert.equal((await call('/auth/login',{account:'one@fixture.invalid',password})).status,200);
});

test('Real Worker reclaims expired auth limit keys through an indexed bounded batch, not accumulating hourly identities forever',async t=>{
 let now=1800000000000;t.mock.method(Date,'now',()=>now);
 const{sqlite,call}=await workerFixture(t);
 for(let hour=0;hour<3;hour++){
  for(let i=0;i<40;i++)assert.equal((await call('/auth/email-login',{email:`hour-${hour}-${i}@fixture.invalid`,code:'000000'},'','192.0.2.100')).status,400);
  assert.ok(sqlite.prepare('SELECT COUNT(*) n FROM auth_flow_limits').get().n<=41);
  now+=3600000;
 }
 now+=365*86400000;
 assert.equal((await call('/auth/check',{account:'one'},'','192.0.2.101')).status,200);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM auth_flow_limits').get().n,1);
 const insert=sqlite.prepare('INSERT INTO auth_flow_limits(id,window,total) VALUES(?,?,1)');
 for(let i=0;i<1000;i++)insert.run('expired-fixture-'+i,now-7200000);
 const before=sqlite.prepare('SELECT COUNT(*) n FROM auth_flow_limits').get().n;
 assert.equal((await call('/auth/check',{account:'two'},'','192.0.2.102')).status,200);
 const after=sqlite.prepare('SELECT COUNT(*) n FROM auth_flow_limits').get().n;
 assert.ok(before-after>0&&before-after<=128,'one request must only reclaim a bounded batch');
 for(let i=0;i<8;i++)assert.equal((await call('/auth/check',{account:'two'},'','192.0.2.102')).status,200);
 assert.equal(sqlite.prepare('SELECT COUNT(*) n FROM auth_flow_limits WHERE window<=?').get(now-3600000).n,0);
 const plan=sqlite.prepare('EXPLAIN QUERY PLAN SELECT id FROM auth_flow_limits WHERE window<=? ORDER BY window LIMIT 128').all(now-3600000);
 assert.ok(plan.some(row=>/auth_flow_limits_window/.test(row.detail)),JSON.stringify(plan));
});

test('The authenticated legacy email-code consumer shares IP and target-mailbox limits before guessing or consuming any code',async t=>{
 for(const scope of ['ip','email']){
  const{sqlite,call}=await workerFixture(t);addUser(sqlite);const email=`change-${scope}@fixture.invalid`;
  sqlite.prepare('INSERT INTO sessions VALUES(?,?,?)').run('change-session',1,Date.now()+600000);
  sqlite.prepare('INSERT INTO verification_codes(email,code,expires_at,sent_at,attempts) VALUES(?,?,?,?,0)').run(email,'123456',Date.now()+600000,Date.now());
  for(let i=0;i<40;i++)assert.equal((await call('/auth/email-login',{email:scope==='ip'?`other-${i}@fixture.invalid`:email,code:'000000'},'',scope==='ip'?'192.0.2.110':`198.51.100.${i}`)).status,400);
  const response=await call('/auth/email',{currentPassword:password,newEmail:email,code:'123456'},'change-session',scope==='ip'?'192.0.2.110':'203.0.113.1');
  assert.equal(response.status,429,scope);
  assert.equal(sqlite.prepare('SELECT attempts FROM verification_codes WHERE email=?').get(email).attempts,0);
  assert.equal(sqlite.prepare('SELECT email FROM users WHERE id=1').get().email,'one@fixture.invalid');
 }
});

test('Worker schema startup keeps 0013 shared tables with D1 exec newline semantics and a pre-existing account database',async t=>{
 for(const existing of [false,true]){
  const{sqlite,DB}=emptyDatabase();t.after(()=>sqlite.close());
  if(existing)sqlite.exec("CREATE TABLE users(id INTEGER PRIMARY KEY,email TEXT UNIQUE,salt TEXT,hash TEXT,created_at TEXT);CREATE TABLE sessions(token TEXT PRIMARY KEY,user_id INTEGER,expires_at INTEGER);INSERT INTO users VALUES(1,'old@fixture.invalid','salt','hash','2026-01-01');INSERT INTO sessions VALUES('old-session',1,9999999999999);");
  DB.exec=async sql=>{for(const line of sql.split('\n'))if(line.trim()&&!line.trim().startsWith('--'))sqlite.exec(line);};
  const{default:worker}=await import(`../src/index.js?auth-startup-${existing}`);
  const response=await worker.fetch(new Request(origin+'/health'),{DB},{waitUntil(){}});assert.equal(response.status,200,await response.clone().text());assert.equal((await response.json()).status,'ok');
  for(const table of ['auth_email_codes','auth_flow_limits','auth_password_resets','passkey_users','passkeys','passkey_domains','passkey_handoffs','passkey_challenges'])assert.ok(sqlite.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name=?").get(table),table);
  if(existing){assert.equal(sqlite.prepare('SELECT email FROM users WHERE id=1').get().email,'old@fixture.invalid');assert.equal(sqlite.prepare('SELECT token FROM sessions WHERE user_id=1').get().token,'old-session');}
 }
});

test('real reply-feedback route records the authenticated owner and exposes records only to admin',async t=>{
 const {sqlite,env,call,get}=await workerFixture(t);
 env.ADMIN_TOKEN='reply-admin-fixture';addUser(sqlite);
 sqlite.prepare('INSERT INTO sessions(token,user_id,expires_at) VALUES(?,?,?)').run('reply-session-fixture',1,Date.now()+60000);
 const body={conversation_id:crypto.randomUUID(),message_id:crypto.randomUUID(),version_id:crypto.randomUUID(),model_id:'deepseek-flash',rating:-1,reasons:['inaccurate'],comment:'Fixture correction',question:'Fixture question',answer:'Fixture answer',user_id:999};
 assert.equal((await call('/tochat/feedback',body)).status,401);
 const response=await call('/tochat/feedback',body,'reply-session-fixture');
 assert.equal(response.status,200,await response.clone().text());
 assert.equal((await response.json()).ok,true);
 assert.equal(sqlite.prepare('SELECT user_id FROM reply_feedback').get().user_id,1);
 assert.equal((await get('/admin/feedback','reply-session-fixture')).status,401);
 const admin=await get('/admin/feedback','reply-admin-fixture');
 assert.equal(admin.status,200);
 assert.equal((await admin.json()).feedback[0].comment,'Fixture correction');
});
