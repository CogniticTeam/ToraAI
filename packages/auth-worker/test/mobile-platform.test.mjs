import{test,after}from'node:test';import assert from'node:assert/strict';import{DatabaseSync}from'node:sqlite';import{registerHooks}from'node:module';import{readFileSync}from'node:fs';
const hooks=registerHooks({load(url,ctx,next){if(url.endsWith('.sql'))return{format:'module',shortCircuit:true,source:`export default ${JSON.stringify(readFileSync(new URL(url),'utf8'))}`};return next(url,ctx)}});after(()=>hooks.deregister());
const{ensureMobile,applyMobilePolicy,mobileEntitlements,handleMobilePlatform,handleAdminMobile,deleteMobileAccount}=await import('../src/mobile-platform.js');
const{digest}=await import('../src/auth-security.js');
const { appleDeletionChallenge } = await import('../src/apple-account-deletion.js');
function fixture(){const sql=new DatabaseSync(':memory:');sql.exec("PRAGMA foreign_keys=ON;CREATE TABLE users(id INTEGER PRIMARY KEY,username TEXT,email TEXT);INSERT INTO users VALUES(1,'one','one@fixture.invalid'),(2,'two','two@fixture.invalid');CREATE TABLE auth_flow_limits(id TEXT PRIMARY KEY,window INTEGER,total INTEGER);CREATE TABLE sessions(token TEXT PRIMARY KEY,user_id INTEGER REFERENCES users(id),expires_at INTEGER);INSERT INTO sessions VALUES('first',1,9999999999999),('second',2,9999999999999);CREATE TABLE auth_email_codes(email TEXT,purpose TEXT,user_id INTEGER,code_hash TEXT,sent_at INTEGER,expires_at INTEGER,attempts INTEGER DEFAULT 0,PRIMARY KEY(email,purpose));");let chain=Promise.resolve();const DB={prepare(query){const make=(args=[])=>({bind:(...v)=>make(v),first:async()=>sql.prepare(query).get(...args)||null,all:async()=>({results:sql.prepare(query).all(...args)}),run:async()=>({meta:{changes:sql.prepare(query).run(...args).changes}})});return make()},batch(items){const work=chain.then(async()=>{sql.exec('BEGIN');try{const result=[];for(const x of items)result.push(await x.run());sql.exec('COMMIT');return result}catch(e){sql.exec('ROLLBACK');throw e}});chain=work.catch(()=>{});return work}};const env={DB};const user={id:1,email:'one@fixture.invalid'};const request=(path,body,method='POST')=>new Request('https://fixture.invalid'+path,{method,headers:{'content-type':'application/json'},body:body===undefined?undefined:JSON.stringify(body)});return{sql,DB,env,user,request}}
async function turn(f,conversationID,category,messageID=crypto.randomUUID()){return applyMobilePolicy(f.DB,{userID:1,conversationID,messageID,category,fingerprint:category})}
test('six consecutive insults close only that conversation, not the account',async()=>{const f=fixture();try{for(let i=0;i<5;i++){const d=await turn(f,'one','abuse');assert.equal(d.closed,false)}const d=await turn(f,'one','abuse');assert.equal(d.closed,true);assert.equal(d.abuseCount,6);assert.equal((await turn(f,'two','safe')).allowed,true);assert.equal(f.sql.prepare('SELECT COUNT(*) n FROM enforcement_cases').get().n,0)}finally{f.sql.close()}});
test('a legitimate turn resets a consecutive strike sequence',async()=>{const f=fixture();try{for(let i=0;i<5;i++)await turn(f,'one','unsafe');await turn(f,'one','safe');const d=await turn(f,'one','unsafe');assert.equal(d.unsafeCount,1);assert.equal(d.closed,false)}finally{f.sql.close()}});
test('retries are idempotent and cannot reuse a prior message to bypass another conversation',async()=>{const f=fixture();try{const id=crypto.randomUUID();await turn(f,'one','unsafe',id);await turn(f,'one','unsafe',id);assert.equal(f.sql.prepare('SELECT unsafe_count n FROM mobile_conversation_policy').get().n,1);assert.equal((await turn(f,'two','safe',id)).allowed,false)}finally{f.sql.close()}});
test('the fifth consecutive unsafe conversation produces an auditable 72 hour ban',async()=>{const f=fixture();try{let d;const start=Date.now();for(let c=0;c<5;c++)for(let i=0;i<6;i++)d=await turn(f,'unsafe-'+c,'unsafe');assert.ok(d.bannedUntil>=start+3*86400000);const row=f.sql.prepare('SELECT * FROM enforcement_cases').get();assert.equal(row.rule,'mobile_repeated_unsafe');assert.equal(row.status,'automatic');assert.equal(row.user_id,1)}finally{f.sql.close()}});
test('mobile rights require the internal flag and are isolated by account',async()=>{const f=fixture();try{await ensureMobile(f.DB);f.sql.prepare('INSERT INTO mobile_entitlements VALUES(1,0,1,1,0)').run();assert.equal((await mobileEntitlements(f.DB,1)).unlimited,false);await handleAdminMobile(f.request('/admin/mobile/entitlements',{userID:1,internal:true,unlimited:true,moderationExempt:true}),f.env);assert.equal((await mobileEntitlements(f.DB,1)).unlimited,true);assert.equal((await mobileEntitlements(f.DB,2)).unlimited,false);assert.equal(f.sql.prepare('SELECT COUNT(*) n FROM mobile_admin_audit').get().n,1)}finally{f.sql.close()}});
test('roles are reviewed by purpose and built-in Covey is not editable',async()=>{const f=fixture();try{const classifier=async()=> 'safe';const response=await handleMobilePlatform(f.request('/mobile/agents',{id:'covey',name:'changed',prompt:'changed'}),f.env,f.user,{classifier});assert.equal(response.status,403);const create=await handleMobilePlatform(f.request('/mobile/agents',{id:'teacher',name:'Math',prompt:'Teach mathematics'}),f.env,f.user,{classifier});assert.equal(create.status,200);assert.equal(f.sql.prepare('SELECT user_id FROM mobile_agents').get().user_id,1)}finally{f.sql.close()}});
test('a verified deletion removes only the requesting account and all of its sessions',async()=>{const f=fixture();try{await ensureMobile(f.DB);const hash=await digest('login:one@fixture.invalid:123456');f.sql.prepare('INSERT INTO auth_email_codes VALUES(?,?,?,?,?,?,0)').run(f.user.email,'login',1,hash,Date.now(),Date.now()+60000);const bad=await deleteMobileAccount(f.request('/account',{confirmation:'DELETE',code:'999999'},'DELETE'),f.env,f.user);assert.equal(bad.status,401);assert.ok(f.sql.prepare('SELECT id FROM users WHERE id=1').get());const deleted=await deleteMobileAccount(f.request('/account',{confirmation:'DELETE',code:'123456'},'DELETE'),f.env,f.user);assert.equal(deleted.status,200);assert.equal(f.sql.prepare('SELECT id FROM users WHERE id=1').get(),undefined);assert.ok(f.sql.prepare('SELECT id FROM users WHERE id=2').get());assert.equal(f.sql.prepare('SELECT COUNT(*) n FROM sessions').get().n,1)}finally{f.sql.close()}});

test('Apple-linked deletion verifies the subject, exchanges the code and revokes before deleting', async t => {
  const f = fixture();
  t.after(() => f.sql.close());
  f.sql.exec('CREATE TABLE apple_identities(subject TEXT PRIMARY KEY,user_id INTEGER); INSERT INTO apple_identities VALUES(\'fixture-apple\',1);');
  const keyPair = await crypto.subtle.generateKey(
    { name:'RSASSA-PKCS1-v1_5', modulusLength:2048, publicExponent:new Uint8Array([1,0,1]), hash:'SHA-256' }, true, ['sign','verify']);
  const jwk = { ...await crypto.subtle.exportKey('jwk',keyPair.publicKey), kid:'fixture', alg:'RS256', use:'sig' };
  const env = { ...f.env, APPLE_CLIENT_SECRET:'fixture-secret' };
  const challenged = await appleDeletionChallenge(f.request('/account/deletion/apple/challenge',{}),env,f.user);
  assert.equal(challenged.status,200);
  const challenge = await challenged.json();
  const now = Math.floor(Date.now()/1000);
  const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const claims = { iss:'https://appleid.apple.com', aud:'com.cogniticteam.tora',
    sub:'fixture-apple', nonce:await digest(challenge.nonce), iat:now, exp:now+300 };
  const unsigned = encode({alg:'RS256',kid:jwk.kid}) + '.' + encode(claims);
  const signature = await crypto.subtle.sign('RSASSA-PKCS1-v1_5',keyPair.privateKey,Buffer.from(unsigned));
  const identityToken = unsigned + '.' + Buffer.from(signature).toString('base64url');
  const calls = [];
  env.APPLE_AUTH_HTTP = { async fetch(url, { body, redirect }) {
    assert.equal(redirect,'manual');
    const path = new URL(url).pathname;
    calls.push(path);
    if (path === '/auth/keys') return Response.json({keys:[jwk]});
    if (path === '/auth/token') {
      assert.equal(body.get('code'),'authorization-code-fixture');
      assert.equal(body.get('client_secret'),'fixture-secret');
      return Response.json({refresh_token:'refresh-token-fixture', id_token:identityToken});
    }
    assert.equal(path,'/auth/revoke');
    assert.equal(body.get('token'),'refresh-token-fixture');
    assert.equal(body.get('token_type_hint'),'refresh_token');
    assert.ok(f.sql.prepare('SELECT id FROM users WHERE id=1').get());
    return new Response(null,{status:200});
  }};
  const emailProof = await digest('login:one@fixture.invalid:123456');
  f.sql.prepare('INSERT INTO auth_email_codes VALUES(?,?,?,?,?,?,0)')
    .run(f.user.email,'login',1,emailProof,Date.now(),Date.now()+60000);
  const deleted = await deleteMobileAccount(f.request('/account',{
    confirmation:'DELETE', code:'123456',
    appleProof:{challengeID:challenge.id, identityToken, authorizationCode:'authorization-code-fixture'},
  },'DELETE'),env,f.user);
  assert.equal(deleted.status,200);
  assert.deepEqual(calls,['/auth/keys','/auth/token','/auth/revoke']);
  assert.equal(f.sql.prepare('SELECT id FROM users WHERE id=1').get(),undefined);
  assert.ok(f.sql.prepare('SELECT id FROM users WHERE id=2').get());
  assert.equal(f.sql.prepare('SELECT subject FROM apple_identities WHERE user_id=1').get(),undefined);
});
