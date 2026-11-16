import {test,after} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {registerHooks} from 'node:module';
import {readFileSync} from 'node:fs';

const hooks=registerHooks({load(url,context,next){if(/\.(sql|html)$/.test(url))return{format:'module',shortCircuit:true,source:`export default ${JSON.stringify(readFileSync(new URL(url),'utf8'))}`};return next(url,context);}});
after(()=>hooks.deregister());
const {handleAppleAuth,appleLinkState,verifyAppleIdentityToken}=await import('../src/apple-auth.js');
const pair=await crypto.subtle.generateKey({name:'RSASSA-PKCS1-v1_5',modulusLength:2048,publicExponent:new Uint8Array([1,0,1]),hash:'SHA-256'},true,['sign','verify']);
const jwk={...await crypto.subtle.exportKey('jwk',pair.publicKey),kid:'fixture-key',alg:'RS256',use:'sig'};
const b64=value=>Buffer.from(value).toString('base64url');
async function token(nonce,changes={},header={}){
 const now=Math.floor(Date.now()/1000);
 const parts=[b64(JSON.stringify({alg:'RS256',kid:jwk.kid,...header})),b64(JSON.stringify({iss:'https://appleid.apple.com',aud:'com.cogniticteam.tora',sub:'fixture-apple-user',nonce,email:'new@fixture.invalid',email_verified:'true',iat:now,exp:now+600,...changes}))];
 const signature=await crypto.subtle.sign('RSASSA-PKCS1-v1_5',pair.privateKey,new TextEncoder().encode(parts.join('.')));
 return parts.join('.')+'.'+b64(signature);
}
function fixture(){
 const sqlite=new DatabaseSync(':memory:');
 sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY,email TEXT UNIQUE,username TEXT UNIQUE,salt TEXT,hash TEXT,created_at TEXT,banned INTEGER DEFAULT 0);CREATE TABLE sessions(token TEXT PRIMARY KEY,user_id INTEGER,expires_at INTEGER);CREATE TABLE auth_flow_limits(id TEXT PRIMARY KEY,window INTEGER,total INTEGER);CREATE INDEX flow_expiry ON auth_flow_limits(window);');
 sqlite.prepare("INSERT INTO users(id,email,username,salt,hash,created_at) VALUES(1,'one@fixture.invalid','one','salt','hash','today'),(2,'two@fixture.invalid','two','salt','hash','today')").run();
 const DB={prepare(sql){const statement=args=>({bind:(...v)=>statement(v),first:async()=>sqlite.prepare(sql).get(...args)||null,all:async()=>({results:sqlite.prepare(sql).all(...args)}),run:async()=>{const row=sqlite.prepare(sql).run(...args);return{meta:{last_row_id:Number(row.lastInsertRowid),changes:row.changes}};}});return statement([]);},exec:async sql=>sqlite.exec(sql),batch:async items=>{sqlite.exec('BEGIN');try{const result=[];for(const item of items)result.push(await item.run());sqlite.exec('COMMIT');return result;}catch(error){sqlite.exec('ROLLBACK');throw error;}}};
 const env={DB};
 const fetcher=async (url,options)=>{assert.equal(url,'https://appleid.apple.com/auth/keys');assert.equal(options.redirect,'manual','Workers must not reject the fetch before it reaches Apple');return Response.json({keys:[jwk]});};
 let sessions=0;
 const dependencies={makeSalt:async()=>'fixture-salt',hashPassword:async()=> 'unguessable-password-hash',createSession:async(db,id)=>{sessions++;const value='session-'+sessions;await db.prepare('INSERT INTO sessions VALUES(?,?,?)').bind(value,id,Date.now()+60000).run();return value;}};
 const call=(path,body,user=null)=>handleAppleAuth(new Request('https://api.cogniticteam.com/auth/apple'+path,{method:body===undefined?'GET':'POST',headers:{'content-type':'application/json','cf-connecting-ip':'192.0.2.1'},body:body===undefined?undefined:JSON.stringify(body)}),env,user,dependencies,fetcher);
 const challenge=async(intent='login',user=null)=>{const result=await call('/challenge',{intent},user);assert.equal(result.status,200);const body=await result.json();const row=sqlite.prepare('SELECT * FROM apple_auth_challenges WHERE id=?').get(body.id);return{...body,hash:row.nonce_hash};};
 return{sqlite,DB,env,call,challenge,fetcher};
}

test('Apple tokens reject wrong signature, issuer, audience, nonce, expiry and algorithm',async()=>{
 const f=fixture();try{
  const challenge=await f.challenge();
  const options={nonceHash:challenge.hash,createdAt:Date.now(),fetcher:f.fetcher};
  assert.equal((await verifyAppleIdentityToken(await token(challenge.hash),options)).sub,'fixture-apple-user');
  for(const changes of [{iss:'https://evil.invalid'},{aud:'another-app'},{nonce:'wrong'},{exp:1},{iat:Math.floor(Date.now()/1000)+300}])await assert.rejects(verifyAppleIdentityToken(await token(challenge.hash,changes),options));
  await assert.rejects(verifyAppleIdentityToken(await token(challenge.hash,{}, {alg:'HS256'}),options));
  const good=await token(challenge.hash),parts=good.split('.');parts[2]=(parts[2][0]==='A'?'B':'A')+parts[2].slice(1);
  await assert.rejects(verifyAppleIdentityToken(parts.join('.'),options));
 }finally{f.sqlite.close();}
});

test('Apple public keys never follow redirects or accept an unavailable provider',async()=>{
 const f=fixture();try{
  const c=await f.challenge(),proof=await token(c.hash);
  for(const status of [301,302,307,308,403,500]){
   let calls=0;
   const fetcher=async(url,options)=>{calls++;assert.equal(url,'https://appleid.apple.com/auth/keys');assert.equal(options.redirect,'manual');return new Response(null,{status,headers:{location:'https://untrusted.invalid/keys'}});};
   await assert.rejects(verifyAppleIdentityToken(proof,{nonceHash:c.hash,createdAt:Date.now(),fetcher}),/provider_unavailable/);
   assert.equal(calls,1);
  }
 }finally{f.sqlite.close();}
});

test('Apple login creates a verified identity once and consumes its challenge only once',async()=>{
 const f=fixture();try{
  const c=await f.challenge(),proof={challenge_id:c.id,identity_token:await token(c.hash)};
  const response=await f.call('/login',proof);assert.equal(response.status,200);assert.ok((await response.json()).token);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM users').get().n,3);
  assert.equal((await f.call('/login',proof)).status,401);
  const next=await f.challenge();assert.equal((await f.call('/login',{challenge_id:next.id,identity_token:await token(next.hash)})).status,200);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM users').get().n,3);
 }finally{f.sqlite.close();}
});

test('An Apple email match cannot silently attach to an existing Tora account',async()=>{
 const f=fixture();try{
  const c=await f.challenge();
  const response=await f.call('/login',{challenge_id:c.id,identity_token:await token(c.hash,{email:'one@fixture.invalid'})});
  assert.equal(response.status,409);assert.equal((await response.json()).code,'apple_link_required');
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM apple_identities').get().n,0);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,0);
 }finally{f.sqlite.close();}
});

test('Linking requires the issuing Tora session and prevents account/subject replacement',async()=>{
 const f=fixture();try{
  const one={id:1},two={id:2};
  assert.equal((await f.call('/challenge',{intent:'link'})).status,401);
  const c=await f.challenge('link',one),proof={challenge_id:c.id,identity_token:await token(c.hash)};
  assert.equal((await f.call('/link',proof,two)).status,401);
  assert.equal((await f.call('/link',proof,one)).status,200);
  assert.equal((await appleLinkState(f.DB,1)).linked,true);
  const other=await f.challenge('link',two);
  assert.equal((await f.call('/link',{challenge_id:other.id,identity_token:await token(other.hash)},two)).status,409);
  const replacement=await f.challenge('link',one);
  assert.equal((await f.call('/link',{challenge_id:replacement.id,identity_token:await token(replacement.hash,{sub:'different-apple-user'})},one)).status,409);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM apple_identities').get().n,1);
 }finally{f.sqlite.close();}
});

test('Expired, cross-intent and unverified-email authorizations never mint sessions',async()=>{
 const f=fixture();try{
  const c=await f.challenge();f.sqlite.prepare('UPDATE apple_auth_challenges SET expires_at=1 WHERE id=?').run(c.id);
  assert.equal((await f.call('/login',{challenge_id:c.id,identity_token:await token(c.hash)})).status,401);
  const link=await f.challenge('link',{id:1});
  assert.equal((await f.call('/login',{challenge_id:link.id,identity_token:await token(link.hash)})).status,401);
  const unverified=await f.challenge();
  assert.equal((await f.call('/login',{challenge_id:unverified.id,identity_token:await token(unverified.hash,{email_verified:false})})).status,422);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,0);
 }finally{f.sqlite.close();}
});

test('The real Worker exchanges an Apple identity for its normal persisted Tora session',async()=>{
 const f=fixture(),originalFetch=globalThis.fetch;
 try{
  f.sqlite.exec('ALTER TABLE users ADD COLUMN avatar TEXT');
  const {default:worker}=await import(process.env.TORA_APPLE_WORKER_ENTRY || '../src/index.js?apple-integration');
  globalThis.fetch=f.fetcher;
  const ctx={waitUntil(promise){promise.catch(()=>{});}};
  const call=(path,body,session)=>worker.fetch(new Request('https://api.cogniticteam.com'+path,{method:body?'POST':'GET',headers:{'content-type':'application/json',...(session?{authorization:'Bearer '+session}:{})},body:body?JSON.stringify(body):undefined}),f.env,ctx);
  const c=await (await call('/auth/apple/challenge',{intent:'login'})).json();
  const row=f.sqlite.prepare('SELECT nonce_hash FROM apple_auth_challenges WHERE id=?').get(c.id);
  const response=await call('/auth/apple/login',{challenge_id:c.id,identity_token:await token(row.nonce_hash)});
  assert.equal(response.status,200,await response.clone().text());
  const {token:session}=await response.json();
  const profile=await call('/auth/me',null,session);
  assert.equal(profile.status,200);assert.equal((await profile.json()).email,'new@fixture.invalid');
  const linked=await call('/auth/apple',null,session);assert.equal((await linked.json()).linked,true);
 }finally{globalThis.fetch=originalFetch;f.sqlite.close();}
});
