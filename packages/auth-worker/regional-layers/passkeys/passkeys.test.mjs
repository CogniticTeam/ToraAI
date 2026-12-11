// node --test regional-layers/passkeys/passkeys.test.mjs  (after building build/tora-passkeys.mjs)
// Drives the bundled module with a software P-256 authenticator: add a passkey, then log in with it.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {createHash,generateKeyPairSync,sign,randomBytes} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {handleCoveyPasskeys,isPasskeyPath} from './build/tora-passkeys.mjs';

const ORIGIN='https://api.cogniticteam.com',TTL=30*24*3600*1000;
const b64u=bytes=>Buffer.from(bytes).toString('base64url');

function database(){
 const sqlite=new DatabaseSync(':memory:');
 sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY,email TEXT UNIQUE,username TEXT UNIQUE,salt TEXT,hash TEXT,created_at TEXT,avatar TEXT,banned INTEGER);CREATE TABLE sessions(token TEXT PRIMARY KEY,user_id INTEGER,expires_at INTEGER);');
 sqlite.exec(readFileSync(new URL('../../migrations/0013_auth_passkeys.sql',import.meta.url),'utf8'));
 sqlite.prepare("INSERT INTO users(id,email,username,salt,hash,created_at) VALUES(1,'one@fixture.invalid','one','s','pw:right','2026-12-11')").run();
 const DB={prepare(sql){const statement=args=>({bind:(...values)=>statement(values),first:async()=>sqlite.prepare(sql).get(...args)||null,all:async()=>({results:sqlite.prepare(sql).all(...args)}),run:async()=>{const r=sqlite.prepare(sql).run(...args);return{meta:{changes:r.changes}};}});return statement([]);},batch:async statements=>{sqlite.exec('BEGIN');try{const out=[];for(const s of statements)out.push(await s.run());sqlite.exec('COMMIT');return out;}catch(e){sqlite.exec('ROLLBACK');throw e;}}};
 return{sqlite,DB};
}
function setup(){
 const {sqlite,DB}=database();
 const helpers={
  SESSION_TTL_MS:TTL,
  hashPassword:async(password,salt)=>`pw:${password}`,
  timingSafeEqual:(a,b)=>a===b,
  createSession:async(db,userId)=>{const token=randomBytes(24).toString('hex');sqlite.prepare('INSERT INTO sessions VALUES(?,?,?)').run(token,userId,Date.now()+TTL);return token;},
  userFromRequest:async(db,request)=>{const token=(request.headers.get('authorization')||'').slice(7);return sqlite.prepare('SELECT u.* FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token=? AND s.expires_at>?').get(token,Date.now())||null;},
 };
 const call=async(path,body,{token,method='POST'}={})=>{
  const response=await handleCoveyPasskeys(new Request(ORIGIN+path,{method,headers:{'content-type':'application/json',...(token?{authorization:'Bearer '+token}:{})},...(method==='GET'?{}:{body:JSON.stringify(body??{})})}),{DB},helpers);
  const type=response.headers.get('content-type')||'';
  return{status:response.status,body:type.includes('json')?await response.json():await response.text()};
 };
 return{sqlite,helpers,call};
}

// Minimal CBOR for the shapes WebAuthn needs.
function cbor(value){
 const head=(major,n)=>n<24?Buffer.from([major<<5|n]):n<256?Buffer.from([major<<5|24,n]):Buffer.from([major<<5|25,n>>8,n&255]);
 if(typeof value==='number')return value>=0?head(0,value):head(1,-1-value);
 if(typeof value==='string'){const b=Buffer.from(value);return Buffer.concat([head(3,b.length),b]);}
 if(value instanceof Uint8Array)return Buffer.concat([head(2,value.length),value]);
 if(value instanceof Map)return Buffer.concat([head(5,value.size),...[...value].flatMap(([k,v])=>[cbor(k),cbor(v)])]);
 throw new Error('cbor type');
}
function authenticator(){
 const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'P-256'});
 const jwk=publicKey.export({format:'jwk'});
 const credentialId=randomBytes(32),handle={value:null};let counter=0;
 const rpHash=createHash('sha256').update('cogniticteam.com').digest();
 const clientData=(type,challenge,origin=ORIGIN)=>Buffer.from(JSON.stringify({type,challenge,origin,crossOrigin:false}));
 return{
  create(options,origin){
   assert.equal(options.rp.id,'cogniticteam.com');
   handle.value=options.user.id;
   const cose=cbor(new Map([[1,2],[3,-7],[-1,1],[-2,Buffer.from(jwk.x,'base64url')],[-3,Buffer.from(jwk.y,'base64url')]]));
   const authData=Buffer.concat([rpHash,Buffer.from([0x45]),Buffer.alloc(4),Buffer.alloc(16),Buffer.from([0,credentialId.length]),credentialId,cose]);
   const attestationObject=cbor(new Map([['fmt','none'],['attStmt',new Map()],['authData',authData]]));
   return{id:b64u(credentialId),rawId:b64u(credentialId),type:'public-key',clientExtensionResults:{},response:{clientDataJSON:b64u(clientData('webauthn.create',options.challenge,origin)),attestationObject:b64u(attestationObject),transports:['internal','hybrid']}};
  },
  get(options,origin){
   counter+=1;const count=Buffer.alloc(4);count.writeUInt32BE(counter);
   const authData=Buffer.concat([rpHash,Buffer.from([0x05]),count]);
   const data=clientData('webauthn.get',options.challenge,origin);
   const signature=sign('sha256',Buffer.concat([authData,createHash('sha256').update(data).digest()]),{key:privateKey,dsaEncoding:'der'});
   return{id:b64u(credentialId),rawId:b64u(credentialId),type:'public-key',clientExtensionResults:{},response:{clientDataJSON:b64u(data),authenticatorData:b64u(authData),signature:b64u(signature),userHandle:handle.value}};
  },
 };
}

async function addPasskey(call,token,device){
 const start=await call('/auth/passkeys/start',{purpose:'register',label:'Mac'},{token});
 assert.equal(start.status,200,JSON.stringify(start.body));
 const flow=new URLSearchParams(new URL(start.body.url).hash.slice(1)).get('flow');
 const options=await call('/auth/passkeys/options',{flow});
 assert.equal(options.status,200);assert.equal(options.body.confirmation,undefined);assert.equal(start.body.confirmation,undefined);
 const verify=await call('/auth/passkeys/verify',{flow,id:options.body.id,response:device.create(options.body.options)});
 assert.equal(verify.status,200,JSON.stringify(verify.body));
 assert.equal(verify.body.code,undefined);assert.equal(verify.body.returnURL,'covey://passkey?flow='+flow);
 return start.body;
}

test('routes and browser page',async()=>{
 assert.ok(isPasskeyPath('/auth/passkeys/start'));assert.ok(isPasskeyPath('/account/passkeys'));assert.ok(!isPasskeyPath('/auth/passkeysx'));
 const {call}=setup();
 const page=await call('/auth/passkeys',null,{method:'GET'});
 assert.equal(page.status,200);assert.match(page.body,/Covey/);assert.doesNotMatch(page.body,/Tora/);
});

test('fresh session adds a passkey without a password, then the passkey logs in',async()=>{
 const {call,helpers}=setup();const token=await helpers.createSession(null,1);const device=authenticator();
 const start=await addPasskey(call,token,device);
 assert.equal(start.url.startsWith('https://api.cogniticteam.com/auth/passkeys#flow='),true);
 assert.deepEqual((await call('/auth/passkeys/poll',{id:start.id,pollSecret:start.pollSecret})).body,{status:'complete',registered:true});
 const list=await call('/account/passkeys',null,{token,method:'GET'});assert.equal(list.body.passkeys.length,1);assert.equal(list.body.passkeys[0].label,'Mac');

 const login=await call('/auth/passkeys/start',{purpose:'login'});
 assert.deepEqual((await call('/auth/passkeys/poll',{id:login.body.id,pollSecret:login.body.pollSecret})).body,{status:'pending'});
 const flow=new URLSearchParams(new URL(login.body.url).hash.slice(1)).get('flow');
 const options=await call('/auth/passkeys/options',{flow});
 const verify=await call('/auth/passkeys/verify',{flow,id:options.body.id,response:device.get(options.body.options)});
 assert.equal(verify.status,200,JSON.stringify(verify.body));
 assert.match(verify.body.code,/^[A-Z2-9]{4}-[A-Z2-9]{4}$/);
 assert.equal(verify.body.returnURL,`covey://passkey?flow=${flow}&code=${verify.body.code}`);
 const poll=extra=>call('/auth/passkeys/poll',{id:login.body.id,pollSecret:login.body.pollSecret,...extra});
 // Without the return code the session is not released.
 assert.deepEqual((await poll()).body,{status:'awaiting_code'});
 assert.equal((await poll({code:'AAAA-AAAA'})).body.code,'wrong_code');
 const done=await poll({code:verify.body.code.toLowerCase().replace('-',' ')});
 assert.equal(done.body.status,'complete');assert.equal(done.body.email,'one@fixture.invalid');assert.match(done.body.token,/^[0-9a-f]{48}$/);
 // The result is handed out once.
 assert.equal((await poll({code:verify.body.code})).body.status,'consumed');
});

test('old sessions need the password; wrong origin and wrong poll secret are rejected',async()=>{
 const {call,sqlite}=setup();
 sqlite.prepare('INSERT INTO sessions VALUES(?,?,?)').run('old',1,Date.now()+TTL-3600*1000);
 assert.equal((await call('/auth/passkeys/start',{purpose:'register'},{token:'old'})).body.code,'password_required');
 assert.equal((await call('/auth/passkeys/start',{purpose:'register',password:'wrong'},{token:'old'})).body.code,'password_required');
 const ok=await call('/auth/passkeys/start',{purpose:'register',password:'right'},{token:'old'});assert.equal(ok.status,200);
 assert.equal((await call('/auth/passkeys/poll',{id:ok.body.id,pollSecret:'0'.repeat(64)})).status,410);
 const device=authenticator();
 const flow=new URLSearchParams(new URL(ok.body.url).hash.slice(1)).get('flow');
 const options=await call('/auth/passkeys/options',{flow});
 const bad=await call('/auth/passkeys/verify',{flow,id:options.body.id,response:device.create(options.body.options,'https://evil.example')});
 assert.equal(bad.body.code,'passkey_failed');
 assert.equal((await call('/auth/passkeys/start',{purpose:'register'})).status,401);
});

test('a login assertion from an unknown credential fails',async()=>{
 const {call}=setup();const device=authenticator();
 const login=await call('/auth/passkeys/start',{purpose:'login'});
 const flow=new URLSearchParams(new URL(login.body.url).hash.slice(1)).get('flow');
 const options=await call('/auth/passkeys/options',{flow});
 device.create({rp:{id:'cogniticteam.com'},user:{id:'AAAA'},challenge:'x'});
 const verify=await call('/auth/passkeys/verify',{flow,id:options.body.id,response:device.get(options.body.options)});
 assert.equal(verify.body.code,'passkey_failed');
});

test('five wrong return codes fail the login flow',async()=>{
 const {call,helpers}=setup();const token=await helpers.createSession(null,1);const device=authenticator();
 await addPasskey(call,token,device);
 const login=await call('/auth/passkeys/start',{purpose:'login'});
 const flow=new URLSearchParams(new URL(login.body.url).hash.slice(1)).get('flow');
 const options=await call('/auth/passkeys/options',{flow});
 const verify=await call('/auth/passkeys/verify',{flow,id:options.body.id,response:device.get(options.body.options)});
 const poll=code=>call('/auth/passkeys/poll',{id:login.body.id,pollSecret:login.body.pollSecret,code});
 for(let i=0;i<4;i++)assert.equal((await poll('ZZZZ-ZZZZ')).body.code,'wrong_code');
 assert.equal((await poll('ZZZZ-ZZZZ')).body.status,'failed');
 assert.equal((await poll(verify.body.code)).body.status,'failed');
});

test('the in-app sheet (origin https://cogniticteam.com) registers and logs in; other origins still fail',async()=>{
 const {call,helpers}=setup();const token=await helpers.createSession(null,1);const device=authenticator();
 const APP='https://cogniticteam.com';
 const start=await call('/auth/passkeys/start',{purpose:'register',label:'Covey for Mac'},{token});
 const options=await call('/auth/passkeys/options',{flow:start.body.id});
 const added=await call('/auth/passkeys/verify',{flow:start.body.id,id:options.body.id,response:device.create(options.body.options,APP)});
 assert.equal(added.status,200,JSON.stringify(added.body));
 assert.deepEqual((await call('/auth/passkeys/poll',{id:start.body.id,pollSecret:start.body.pollSecret})).body,{status:'complete',registered:true});

 const login=await call('/auth/passkeys/start',{purpose:'login'});
 const loginOptions=await call('/auth/passkeys/options',{flow:login.body.id});
 const verify=await call('/auth/passkeys/verify',{flow:login.body.id,id:loginOptions.body.id,response:device.get(loginOptions.body.options,APP)});
 assert.equal(verify.status,200,JSON.stringify(verify.body));
 const done=await call('/auth/passkeys/poll',{id:login.body.id,pollSecret:login.body.pollSecret,code:verify.body.code});
 assert.equal(done.body.status,'complete');

 const other=await call('/auth/passkeys/start',{purpose:'login'});
 const otherOptions=await call('/auth/passkeys/options',{flow:other.body.id});
 const bad=await call('/auth/passkeys/verify',{flow:other.body.id,id:otherOptions.body.id,response:device.get(otherOptions.body.options,'https://www.cogniticteam.com')});
 assert.equal(bad.body.code,'passkey_failed');
});
