import {test,after} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {registerHooks} from 'node:module';
import {readFileSync} from 'node:fs';

const hooks=registerHooks({load(url,context,next){if(/\.(sql|html)$/.test(url))return{format:'module',shortCircuit:true,source:`export default ${JSON.stringify(readFileSync(new URL(url),'utf8'))}`};return next(url,context);}});
after(()=>hooks.deregister());
const {handleAppleAuth,appleLinkState,verifyAppleIdentityToken}=await import('../src/apple-auth.js');
const {completeFederatedRegistration}=await import('../src/federated-auth.js');
const {digest}=await import('../src/auth-security.js');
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
 const register=body=>completeFederatedRegistration(new Request('https://api.cogniticteam.com/auth/federated/register',{method:'POST',body:JSON.stringify(body)}),env,dependencies);
 const challenge=async(intent='login',user=null)=>{const result=await call('/challenge',{intent},user);assert.equal(result.status,200);const body=await result.json();const row=sqlite.prepare('SELECT * FROM apple_auth_challenges WHERE id=?').get(body.id);return{...body,hash:row.nonce_hash};};
 return{sqlite,DB,env,call,challenge,fetcher,register};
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
  await assert.rejects(verifyAppleIdentityToken(proof,{
   nonceHash:c.hash,createdAt:Date.now(),
   fetcher:{fetch:async()=>new Response('<html>Invalid key response</html>')},
  }),/provider_unavailable/);
 }finally{f.sqlite.close();}
});

test('Apple first login requires a chosen username and consumes its challenge and registration only once',async()=>{
 const f=fixture();try{
  const c=await f.challenge(),proof={challenge_id:c.id,identity_token:await token(c.hash)};
  const response=await f.call('/login',proof);assert.equal(response.status,202);
  const pending=await response.json();
  assert.match(pending.registration_token,/^[a-f0-9]{64}$/);
  assert.equal(pending.token,undefined);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM users').get().n,2);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,0);
  assert.equal((await f.call('/login',proof)).status,401);
  assert.equal((await f.register(pending)).status,400);
  const taken=await f.register({...pending,username:'one'});
  assert.equal(taken.status,409);assert.equal((await taken.json()).code,'username_taken');
  const created=await f.register({...pending,username:'  新用户名  '});
  assert.equal(created.status,200);assert.ok((await created.json()).token);
  assert.equal(f.sqlite.prepare('SELECT username FROM users WHERE id=3').get().username,'新用户名');
  assert.equal((await f.register({...pending,username:'retry'})).status,401);
  const next=await f.challenge();assert.equal((await f.call('/login',{challenge_id:next.id,identity_token:await token(next.hash)})).status,200);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM users').get().n,3);
 }finally{f.sqlite.close();}
});

test('An Apple email match permits a distinct account without attaching to the existing user',async()=>{
 const f=fixture();try{
  const c=await f.challenge();
  const response=await f.call('/login',{challenge_id:c.id,identity_token:await token(c.hash,{email:'one@fixture.invalid'})});
  assert.equal(response.status,202);
  const pending=await response.json();
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM apple_identities').get().n,0);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n,0);
  assert.equal((await f.register({...pending,username:'independent-apple'})).status,200);
  assert.deepEqual({...f.sqlite.prepare('SELECT user_id,email FROM apple_identities').get()},{user_id:3,email:'one@fixture.invalid'});
  assert.equal(f.sqlite.prepare('SELECT email FROM users WHERE id=1').get().email,'one@fixture.invalid');
 }finally{f.sqlite.close();}
});

test('Linking requires the issuing Covey session and prevents account/subject replacement',async()=>{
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

test('The real Worker exchanges an Apple identity for its normal persisted Covey session',async()=>{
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
  assert.equal(response.status,202,await response.clone().text());
  const registered=await call('/auth/federated/register',{...await response.json(),username:'apple-fixture'});
  assert.equal(registered.status,200,await registered.clone().text());
  const {token:session}=await registered.json();
  const profile=await call('/auth/me',null,session);
  assert.equal(profile.status,200);
  const user=await profile.json();
  assert.equal(user.email,'new@fixture.invalid');assert.equal(user.username,'apple-fixture');
  const linked=await call('/auth/apple',null,session);assert.equal((await linked.json()).linked,true);
 }finally{globalThis.fetch=originalFetch;f.sqlite.close();}
});

const googleClientID = '317703780625-ff2m44u3kt6g02k65ngonlpe9afs1atv.apps.googleusercontent.com';
let federationTestID = 0;

test('QQ sign-in validates the app audience and verifies a contact email before independent registration', async t => {
  let now = 1800000000000;
  t.mock.method(Date, 'now', () => now);
  const f = fixture();
  const realFetch = globalThis.fetch;
  try {
    const call = await federationClient(f);
    const email = 'one@fixture.invalid';
    let code;
    let clientID = 'wrong-qq-client';
    f.env.QQ_AUTH_HTTP = async (url, options) => {
      const endpoint = new URL(url);
      assert.equal(endpoint.origin + endpoint.pathname, 'https://graph.qq.com/oauth2.0/me');
      assert.equal(endpoint.searchParams.get('access_token'), 'fixture-qq-authorization');
      assert.equal(endpoint.searchParams.get('fmt'), 'json');
      assert.equal(options.redirect, 'manual');
      return new Response(`callback(${JSON.stringify({ client_id: clientID, openid: 'fixture-open-id' })});`);
    };
    f.env.RESEND_API_KEY = 'fixture-mail-credential';
    globalThis.fetch = async (url, options) => {
      assert.equal(url, 'https://api.resend.com/emails');
      const mail = JSON.parse(options.body);
      assert.deepEqual(mail.to, [email]);
      code = mail.subject.match(/\d{6}$/)?.[0];
      return Response.json({ id: 'fixture-email' });
    };

    const authorization = { access_token: 'fixture-qq-authorization', openid: 'untrusted-client-open-id', supports_optional_email: true };
    assert.equal((await call('/auth/qq/login', authorization)).status, 401);
    clientID = '1906477145';
    const pending = await call('/auth/qq/login', authorization);
    assert.equal(pending.status, 202);
    const proof = await pending.json();
    assert.equal(proof.allows_email_verification, true);
    assert.equal(proof.requires_email_verification, undefined);
    const registration = { registration_token: proof.registration_token, username: 'qq-fixture', email };
    assert.equal((await call('/auth/federated/register', { ...registration, code: '000000' })).status, 400);
    assert.equal((await call('/auth/qq/email-code', registration)).status, 200);
    assert.match(code, /^\d{6}$/);
    assert.equal((await call('/auth/qq/email-code', registration)).status, 429);
    const secondProof = await (await call('/auth/qq/login', authorization)).json();
    const sameMailbox = await call('/auth/qq/email-code', { ...registration, registration_token: secondProof.registration_token });
    assert.equal(sameMailbox.status, 429);
    assert.equal((await sameMailbox.json()).code, 'email_cooldown');
    for (let resend = 0; resend < 7; resend++) {
      now += 60001;
      assert.equal((await call('/auth/qq/email-code', registration)).status, 200);
    }
    const signup = await call('/auth/federated/register', { ...registration, code });
    assert.equal(signup.status, 200);
    const profile = await (await call('/auth/me', null, (await signup.json()).token)).json();
    assert.notEqual(profile.id, 1);
    assert.equal(profile.email, email);
    assert.equal(profile.username, 'qq-fixture');
    assert.equal(f.sqlite.prepare('SELECT subject FROM qq_identities WHERE user_id=?').get(profile.id).subject, 'fixture-open-id');
    assert.equal((await call('/auth/federated/register', { ...registration, code })).status, 401);

    const repeat = await call('/auth/qq/login', authorization);
    assert.equal(repeat.status, 200);
    const same = await (await call('/auth/me', null, (await repeat.json()).token)).json();
    assert.equal(same.id, profile.id);
    assert.equal((await call('/auth/qq/login', { access_token: authorization.access_token })).status, 200);
  } finally {
    globalThis.fetch = realFetch;
    f.sqlite.close();
  }
});

test('QQ registration can omit email and account deletion verifies the same QQ identity', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  const accessToken = 'fixture-qq-owner-token';
  f.env.QQ_AUTH_HTTP = async url => Response.json({
    client_id: '1906477145',
    openid: new URL(url).searchParams.get('access_token') === accessToken ? 'fixture-owner' : 'fixture-other',
  });
  const legacy = await call('/auth/qq/login', { access_token: accessToken });
  assert.equal((await legacy.json()).requires_email_verification, true);
  const authorization = { access_token: accessToken, supports_optional_email: 'true' };
  const pending = await call('/auth/qq/login', authorization);
  assert.equal(pending.status, 202);
  const { registration_token } = await pending.json();
  const registration = { registration_token, username: 'unbound-qq' };
  assert.equal((await call('/auth/federated/register', { ...registration, email: 184 })).status, 400);
  const signup = await call('/auth/federated/register', registration);
  assert.equal(signup.status, 200, await signup.clone().text());
  const { token: session } = await signup.json();
  const { id, email, username } = await (await call('/auth/me', null, session)).json();
  assert.equal(email, '');
  assert.equal(username, 'unbound-qq');
  assert.equal(f.sqlite.prepare('SELECT user_id FROM federated_account_contacts WHERE user_id=?').get(id), undefined);
  assert.equal(f.sqlite.prepare('SELECT subject FROM qq_identities WHERE user_id=?').get(id).subject, 'fixture-owner');

  const legacyLogin = await call('/auth/qq/login', { access_token: accessToken });
  assert.equal((await legacyLogin.json()).code, 'qq_update_required');
  const repeat = await call('/auth/qq/login', authorization);
  assert.equal(repeat.status, 200);
  const { token: secondSession } = await repeat.json();
  assert.equal((await (await call('/auth/me', null, secondSession)).json()).id, id);

  const capability = await (await call('/account/deletion/capability', null, session)).json();
  assert.equal(capability.emailRequired, false);
  assert.equal(capability.appleRequired, false);
  assert.equal((await call('/account/deletion/code', {}, session)).status, 422);
  const deleteAccount = (body, session) => call('/account', body, session, 'DELETE');
  assert.equal((await deleteAccount({ confirmation: 'DELETE', qqAccessToken: accessToken })).status, 401);
  assert.equal((await deleteAccount({ qqAccessToken: accessToken }, session)).status, 400);
  const unverified = await deleteAccount({ confirmation: 'DELETE', code: '123456' }, session);
  assert.equal((await unverified.json()).code, 'qq_deletion_proof_required');
  const wrongAccount = await deleteAccount({ confirmation: 'DELETE', qqAccessToken: 'other-qq-token' }, session);
  assert.equal(wrongAccount.status, 401);
  assert.equal((await wrongAccount.json()).code, 'qq_deletion_proof_required');
  assert.equal((await call('/auth/me', null, session)).status, 200);
  const deleted = await deleteAccount({ confirmation: 'DELETE', qqAccessToken: accessToken }, session);
  assert.equal(deleted.status, 200, await deleted.clone().text());
  assert.equal((await call('/auth/me', null, session)).status, 401);
  assert.equal((await call('/auth/me', null, secondSession)).status, 401);
  assert.equal(f.sqlite.prepare('SELECT subject FROM qq_identities WHERE user_id=?').get(id), undefined);
  assert.ok(f.sqlite.prepare('SELECT id FROM users WHERE id=1').get());
});

test('QQ account linked with Apple can revoke Apple and delete without a contact address', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  f.env.QQ_AUTH_HTTP = async () => Response.json({ client_id: '1906477145', openid: 'fixture-qq-with-apple' });
  const pending = await call('/auth/qq/login', { access_token: 'qq-with-apple-token', supports_optional_email: true });
  const signup = await call('/auth/federated/register', { ...await pending.json(), username: 'qq-plus-apple' });
  assert.equal(signup.status, 200, await signup.clone().text());
  const { token: session } = await signup.json();
  const linkChallenge = await (await call('/auth/apple/challenge', { intent: 'link' }, session)).json();
  const link = await call('/auth/apple/link', {
    challenge_id: linkChallenge.id,
    identity_token: await token(await digest(linkChallenge.nonce)),
  }, session);
  assert.equal(link.status, 200, await link.clone().text());
  f.env.APPLE_CLIENT_SECRET = 'fixture-apple-client-secret';
  const capability = await (await call('/account/deletion/capability', null, session)).json();
  assert.deepEqual(capability, { appleRequired: true, revocationAvailable: true, emailRequired: false });
  const denied = await call('/account', { confirmation: 'DELETE', qqAccessToken: 'qq-with-apple-token' }, session, 'DELETE');
  assert.equal((await denied.json()).code, 'apple_deletion_proof_required');

  const challenge = await (await call('/account/deletion/apple/challenge', {}, session)).json();
  const identityToken = await token(await digest(challenge.nonce));
  let revoked = false;
  f.env.APPLE_AUTH_HTTP = async (url, options) => {
    if (new URL(url).pathname === '/auth/keys') return f.fetcher(url, options);
    if (new URL(url).pathname === '/auth/token') {
      assert.equal(options.body.get('code'), 'fixture-apple-auth-code');
      return Response.json({ refresh_token: 'fixture-apple-refresh', id_token: identityToken });
    }
    assert.equal(new URL(url).pathname, '/auth/revoke');
    assert.equal(options.body.get('token'), 'fixture-apple-refresh');
    revoked = true;
    return new Response(null, { status: 200 });
  };
  const deleted = await call('/account', {
    confirmation: 'DELETE',
    appleProof: { challengeID: challenge.id, identityToken, authorizationCode: 'fixture-apple-auth-code' },
  }, session, 'DELETE');
  assert.equal(deleted.status, 200, await deleted.clone().text());
  assert.equal(revoked, true);
  assert.equal((await call('/auth/me', null, session)).status, 401);
});

test('QQ provider failures and redirects do not create Covey sessions', async () => {
  const f = fixture();
  try {
    const call = await federationClient(f);
    const authorization = { access_token: 'fixture-qq-authorization' };
    for (const status of [302, 429, 503]) {
      f.env.QQ_AUTH_HTTP = async () => new Response('', { status });
      assert.equal((await call('/auth/qq/login', authorization)).status, 503);
    }
    f.env.QQ_AUTH_HTTP = async () => Response.json({ error: 100016 });
    assert.equal((await call('/auth/qq/login', authorization)).status, 401);
    assert.equal(f.sqlite.prepare('SELECT COUNT(*) AS n FROM sessions').get().n, 0);
  } finally {
    f.sqlite.close();
  }
});

async function federationClient(f) {
  f.sqlite.exec('ALTER TABLE users ADD COLUMN avatar TEXT');
  f.env.APPLE_AUTH_HTTP = f.fetcher;
  f.env.GOOGLE_AUTH_HTTP = googleKeys;
  const entry = process.env.TORA_FEDERATED_WORKER_ENTRY || '../src/index.js';
  const { default: worker } = await import(`${entry}?federation-${++federationTestID}`);
  const ctx = { waitUntil(promise) { promise.catch(() => {}); } };
  return (path, body, session, method = body ? 'POST' : 'GET') => worker.fetch(
    new Request('https://api.cogniticteam.com' + path, {
      method,
      headers: { 'content-type': 'application/json', ...(session ? { authorization: 'Bearer ' + session } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    }), f.env, ctx,
  );
}

function googleKeys(url, options) {
  assert.equal(url, 'https://www.googleapis.com/oauth2/v3/certs');
  assert.equal(options.redirect, 'manual');
  return Response.json({ keys: [jwk] });
}

async function providerProof(call, provider, claims = {}) {
  const challenge = await call(`/auth/${provider}/challenge`, { intent: 'login' });
  assert.equal(challenge.status, 200);
  const { id, nonce } = await challenge.json();
  const defaults = provider === 'google' ? { iss: 'https://accounts.google.com', aud: googleClientID } : {};
  return { challenge_id: id, identity_token: await token(await digest(nonce), { ...defaults, ...claims }) };
}

test('Google login rejects invalid claims and keys, and a temporary provider error leaves the challenge usable', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  for (const claims of [
    { aud: 'unrelated-client' }, { iss: 'https://example.invalid' }, { azp: 'other-platform' },
    { nonce: 'not-bound' }, { exp: 5 }, { iat: 5 }, { sub: '' },
  ]) {
    const result = await call('/auth/google/login', await providerProof(call, 'google', claims));
    assert.equal(result.status, 401);
    assert.equal((await result.json()).code, 'google_authorization_invalid');
  }
  const proof = await providerProof(call, 'google');
  const parts = proof.identity_token.split('.');
  parts[2] = (parts[2][0] === 'A' ? 'B' : 'A') + parts[2].slice(1);
  assert.equal((await call('/auth/google/login', { ...proof, identity_token: parts.join('.') })).status, 401);
  const next = await providerProof(call, 'google');
  for (const status of [307, 429, 502]) {
    f.env.GOOGLE_AUTH_HTTP = async () => new Response(null, { status });
    assert.equal((await call('/auth/google/login', next)).status, 503);
  }
  f.env.GOOGLE_AUTH_HTTP = googleKeys;
  assert.equal((await call('/auth/google/login', next)).status, 202);
  assert.equal((await call('/auth/google/login', next)).status, 401);
  const unverified = await providerProof(call, 'google', { email_verified: false });
  assert.equal((await call('/auth/google/login', unverified)).status, 422);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n, 0);
});

test('Apple and Google can open separate accounts with the same email while mailbox login and deletion stay scoped', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  const email = 'one@fixture.invalid';
  const register = async (provider, username) => {
    const proof = await providerProof(call, provider, { email });
    const first = await call(`/auth/${provider}/login`, proof);
    assert.equal(first.status, 202, await first.clone().text());
    const pending = await first.json();
    assert.equal(pending.token, undefined);
    assert.equal((await call('/auth/federated/register', { ...pending, username: ' ' })).status, 400);
    const completed = await call('/auth/federated/register', { ...pending, username });
    assert.equal(completed.status, 200, await completed.clone().text());
    const { token: session } = await completed.json();
    const profile = await (await call('/auth/me', undefined, session)).json();
    assert.equal(profile.email, email);
    assert.equal(profile.username, username);
    assert.equal(profile.login_email, undefined);
    const repeat = await call(`/auth/${provider}/login`, await providerProof(call, provider, { email: 'changed@fixture.invalid' }));
    assert.equal(repeat.status, 200);
    const resumed = await (await call('/auth/me', undefined, (await repeat.json()).token)).json();
    assert.equal(profile.id, resumed.id);
    return { session, profile };
  };
  const apple = await register('apple', 'apple-only');
  const google = await register('google', 'google-only');
  assert.equal(new Set([apple.profile.id, google.profile.id, 1]).size, 3);
  assert.deepEqual(f.sqlite.prepare('SELECT username FROM users ORDER BY id').all().map(row => row.username), ['one', 'two', 'apple-only', 'google-only']);

  let deletionCode;
  f.env.RESEND_API_KEY = 'fixture-only';
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(url, 'https://api.resend.com/emails');
    const message = JSON.parse(options.body);
    assert.deepEqual(message.to, [email]);
    deletionCode = message.subject.match(/\d{6}$/)?.[0];
    return Response.json({});
  });
  assert.equal((await call('/account/deletion/code', {}, google.session)).status, 200);
  assert.match(deletionCode, /^\d{6}$/);
  // A social deletion code cannot be spent on the mailbox account's login.
  assert.equal((await call('/auth/email-login', { email, code: deletionCode })).status, 400);
  assert.equal((await call('/account', { confirmation: 'DELETE', code: deletionCode }, apple.session, 'DELETE')).status, 401);
  assert.equal((await call('/account', { confirmation: 'DELETE', code: deletionCode }, google.session, 'DELETE')).status, 200);
  assert.equal((await call('/auth/me', undefined, google.session)).status, 401);
  assert.equal((await call('/auth/me', undefined, apple.session)).status, 200);
  assert.equal(f.sqlite.prepare('SELECT user_id FROM apple_identities').get().user_id, apple.profile.id);

  const mail = await call('/auth/email-code', { email, purpose: 'login' });
  assert.equal(mail.status, 200);
  const login = await call('/auth/email-login', { email, code: deletionCode });
  assert.equal(login.status, 200);
  assert.equal((await (await call('/auth/me', undefined, (await login.json()).token)).json()).id, 1);
});

test('Multiple valid proofs for one Google identity cannot open duplicate Covey accounts', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  const pending = [];
  for (let index = 0; index < 3; index++) {
    const response = await call('/auth/google/login', await providerProof(call, 'google'));
    assert.equal(response.status, 202);
    pending.push(await response.json());
  }
  await f.DB.prepare('UPDATE federated_signups SET expires_at=1 WHERE token_hash=?').bind(await digest(pending.at(-1).registration_token)).run();
  assert.equal((await call('/auth/federated/register', { ...pending.pop(), username: 'expired' })).status, 401);
  const results = await Promise.all(pending.map((proof, index) => call('/auth/federated/register', { ...proof, username: 'google-' + index })));
  assert.equal(results.filter(response => response.status === 200).length, 1);
  assert.ok(results.every(response => [200, 401, 409].includes(response.status)));
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM google_identities').get().n, 1);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n, 1);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM users').get().n, 3);
});

const gitHubClientID = 'Ov23liyHK0cQGPcKBqmO';
const gitHubCallback = 'https://api.cogniticteam.com/auth/github/callback';

test('GitHub uses one exact HTTPS callback and keeps its application handoff out of the browser', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  const state = 'a'.repeat(64);
  assert.equal((await call('/auth/github/callback')).status, 400);
  assert.equal((await call('/auth/github/callback', {})).status, 405);
  assert.equal((await call('/auth/github/callback?code=valid&state=missing')).status, 400);
  assert.equal((await call('/auth/github/callback?code=one&code=two&state=' + state)).status, 400);
  for (const extra of ['code=fixture-code', 'error=access_denied']) {
    const result = await call('/auth/github/callback?state=' + state + '&' + extra + '&redirect_uri=https://untrusted.invalid');
    assert.equal(result.status, 302);
    assert.equal(result.headers.get('cache-control'), 'no-store');
    assert.equal(result.headers.get('referrer-policy'), 'no-referrer');
    assert.equal(result.headers.get('location'), 'cognitic-tora://auth/github?state=' + state + '&' + extra);
  }
  const unconfigured = await call('/auth/github/start', {});
  assert.equal(unconfigured.status, 503);
  assert.equal((await unconfigured.json()).code, 'github_not_configured');
});

test('GitHub start, callback and sign-in validate the private handoff, PKCE and verified email before registration', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  f.env.GITHUB_CLIENT_SECRET = 'test-fixture-secret';
  const requests = [];
  let codeChallenge;
  let emailVerified = true;
  let login = 'first-account-name';
  f.env.GITHUB_AUTH_HTTP = async (url, options) => {
    requests.push(url);
    assert.equal(options.redirect, 'manual');
    if (url === 'https://github.com/login/oauth/access_token') {
      const body = options.body;
      assert.equal(options.method, 'POST');
      assert.equal(body.get('client_id'), gitHubClientID);
      assert.equal(body.get('client_secret'), f.env.GITHUB_CLIENT_SECRET);
      assert.equal(body.get('redirect_uri'), gitHubCallback);
      assert.equal(body.get('code'), 'fixture-oauth-code');
      const hashed = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(body.get('code_verifier')));
      assert.equal(Buffer.from(hashed).toString('base64url'), codeChallenge);
      return Response.json({ access_token: 'fixture-access-token', refresh_token: 'fixture-refresh-token' });
    }
    assert.equal(options.headers.authorization, 'Bearer fixture-access-token');
    assert.equal(options.headers['x-github-api-version'], '2026-03-10');
    if (url === 'https://api.github.com/user') return Response.json({ id: 7145, login, email: 'public@fixture.invalid' });
    assert.equal(url, 'https://api.github.com/user/emails?per_page=100');
    return Response.json([
      { email: 'unverified@fixture.invalid', primary: false, verified: false },
      { email: 'ONE@fixture.invalid', primary: true, verified: emailVerified },
    ]);
  };

  const newFlow = async () => {
    const issued = await call('/auth/github/start', {});
    assert.equal(issued.status, 200, await issued.clone().text());
    const flow = await issued.json();
    const authorize = new URL(flow.authorization_url);
    assert.equal(authorize.origin + authorize.pathname, 'https://github.com/login/oauth/authorize');
    assert.equal(authorize.searchParams.get('client_id'), gitHubClientID);
    assert.equal(authorize.searchParams.get('redirect_uri'), gitHubCallback);
    assert.equal(authorize.searchParams.get('scope'), 'user:email');
    assert.equal(authorize.searchParams.get('code_challenge_method'), 'S256');
    assert.notEqual(flow.state, flow.handoff_token);
    assert.equal(authorize.searchParams.get('state'), flow.state);
    assert.ok(!authorize.href.includes(flow.handoff_token));
    codeChallenge = authorize.searchParams.get('code_challenge');
    assert.match(codeChallenge, /^[A-Za-z0-9_-]{43}$/);
    const returned = await call('/auth/github/callback?state=' + flow.state + '&code=fixture-oauth-code');
    assert.equal(returned.status, 302);
    const mobile = new URL(returned.headers.get('location'));
    return { state: mobile.searchParams.get('state'), code: mobile.searchParams.get('code'), handoff_token: flow.handoff_token };
  };

  const proof = await newFlow();
  assert.equal((await call('/auth/github/login', { ...proof, handoff_token: 'f'.repeat(64) })).status, 401);
  assert.equal(requests.length, 0);
  const first = await call('/auth/github/login', proof);
  assert.equal(first.status, 202, await first.clone().text());
  const pending = await first.json();
  assert.deepEqual(Object.keys(pending), ['registration_token']);
  assert.equal((await call('/auth/github/login', proof)).status, 401);
  assert.equal((await call('/auth/federated/register', pending)).status, 400);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n, 0);
  const registered = await call('/auth/federated/register', { ...pending, username: 'github-only' });
  assert.equal(registered.status, 200, await registered.clone().text());
  const profile = async (response) => (await call('/auth/me', undefined, (await response.json()).token)).json();
  const created = await profile(registered);
  assert.equal(created.email, 'one@fixture.invalid');
  assert.equal(created.username, 'github-only');
  assert.notEqual(created.id, 1);
  assert.equal(f.sqlite.prepare('SELECT subject FROM github_identities').get().subject, '7145');

  login = 'renamed-github-account';
  emailVerified = false;
  const repeated = await call('/auth/github/login', await newFlow());
  assert.equal(repeated.status, 200);
  assert.equal((await profile(repeated)).id, created.id);
  assert.equal(requests.filter(url => url.includes('/user/emails')).length, 1);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM github_auth_flows').get().n, 0);
});

test('GitHub rejection, upstream redirects and expiry cannot create a Covey session', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  const call = await federationClient(f);
  f.env.GITHUB_CLIENT_SECRET = 'test-fixture-secret';
  const newFlow = async () => {
    const response = await call('/auth/github/start', {});
    assert.equal(response.status, 200);
    const { state, handoff_token } = await response.json();
    return { state, handoff_token, code: 'tested-code' };
  };
  f.env.GITHUB_AUTH_HTTP = async () => new Response(null, { status: 307, headers: { location: 'https://untrusted.invalid' } });
  const unavailable = await call('/auth/github/login', await newFlow());
  assert.equal(unavailable.status, 503);
  f.env.GITHUB_AUTH_HTTP = async (url) => {
    if (url.includes('access_token')) return Response.json({ access_token: 'fixture-token' });
    if (url.includes('/user/emails')) return Response.json([{ email: 'unverified@fixture.invalid', primary: true, verified: false }]);
    return Response.json({ id: 1234, email: 'public@fixture.invalid' });
  };
  const unverified = await call('/auth/github/login', await newFlow());
  assert.equal(unverified.status, 422);
  assert.equal((await unverified.json()).code, 'github_email_required');
  const expiredProof = await newFlow();
  f.sqlite.exec('UPDATE github_auth_flows SET expires_at=0');
  assert.equal((await call('/auth/github/login', expiredProof)).status, 401);
  assert.equal(f.sqlite.prepare('SELECT COUNT(*) n FROM sessions').get().n, 0);
});

test('Schema upgrade preserves in-flight Apple and Google signup proofs while enabling GitHub', async t => {
  const f = fixture();
  t.after(() => f.sqlite.close());
  f.sqlite.exec("CREATE TABLE federated_signups(token_hash TEXT PRIMARY KEY, provider TEXT NOT NULL CHECK(provider IN ('apple','google')), subject TEXT NOT NULL, email TEXT NOT NULL, expires_at INTEGER NOT NULL)");
  const insert = f.sqlite.prepare('INSERT INTO federated_signups VALUES(?,?,?,?,?)');
  insert.run('old-apple', 'apple', 'apple-sub', 'one@fixture.invalid', Date.now() + 60000);
  insert.run('old-google', 'google', 'google-sub', 'two@fixture.invalid', Date.now() + 60000);
  const original = f.sqlite.prepare('SELECT * FROM federated_signups ORDER BY token_hash').all();
  const call = await federationClient(f);
  assert.equal((await call('/health')).status, 200);
  assert.deepEqual(f.sqlite.prepare('SELECT * FROM federated_signups ORDER BY token_hash').all(), original);
  f.sqlite.prepare('INSERT INTO federated_signups VALUES(?,?,?,?,?)').run('new-github', 'github', '123', 'one@fixture.invalid', Date.now() + 60000);
});
