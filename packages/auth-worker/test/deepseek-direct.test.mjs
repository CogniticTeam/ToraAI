import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {handleDeepSeekDirect} from '../src/deepseek-direct.js';
import {defaultCatalog} from '../src/official-model-catalog.js';
import {handleGuestChat} from '../src/guest-chat.js';

function fixture() {
  const sqlite = new DatabaseSync(':memory:');
  const db = {prepare(sql) { return {bind(...args) { return {
    async run() { return sqlite.prepare(sql).run(...args); },
    async first() { return sqlite.prepare(sql).get(...args) || null; }
  }; }}; }};
  return {sqlite, env: {DB:db, DEEPSEEK_API_KEY:'official-direct-fixture-key'}};
}
const request = method => new Request('https://fixture.invalid/tochat/deepseek/direct', {method});

test('only logged-in unbanned accounts receive the official key, with no usage limiter or upstream request', async () => {
  const {sqlite, env} = fixture();
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => { throw Error('Provisioning must not proxy DeepSeek content'); };
  try {
    assert.equal((await handleDeepSeekDirect(request('GET'),env,null)).status,401);
    assert.equal((await handleDeepSeekDirect(request('GET'),env,{id:1,banned:true})).status,403);
    assert.equal((await handleDeepSeekDirect(request('POST'),env,{id:1})).status,405);
    for (let count=0; count<65; count++) {
      const response = await handleDeepSeekDirect(request('GET'),env,{id:1});
      assert.equal(response.status,200);
      assert.match(response.headers.get('cache-control'),/private.*no-store/);
      assert.equal((await response.json()).api_key,env.DEEPSEEK_API_KEY);
    }
    assert.equal(sqlite.prepare("SELECT count(*) n FROM sqlite_master WHERE name LIKE '%limit%'").get().n,0);
  } finally { globalThis.fetch=originalFetch; sqlite.close(); }
});

test('direct access resolves the actual official catalog channel; wrong origins and missing keys fail closed', async () => {
  const {sqlite, env} = fixture();
  try {
    assert.equal((await handleDeepSeekDirect(request('GET'),{...env,DEEPSEEK_API_KEY:''},{id:1})).status,503);
    const catalog = defaultCatalog();
    catalog.channels.find(c => c.secretRef==='DEEPSEEK_API_KEY').url='https://unrelated.example/chat/completions';
    sqlite.prepare('UPDATE official_model_catalog SET document=? WHERE id=1').run(JSON.stringify(catalog));
    const rejected = await handleDeepSeekDirect(request('GET'),env,{id:1});
    assert.equal(rejected.status,503);
    assert.ok(!(await rejected.text()).includes(env.DEEPSEEK_API_KEY));
  } finally { sqlite.close(); }
});

test('guest requests stream only the configured DeepSeek Flash and create no usage or history rows', async t => {
  const {sqlite, env} = fixture();
  t.after(() => sqlite.close());
  let upstreamCalls = 0;
  t.mock.method(globalThis, 'fetch', async (address, options) => {
    upstreamCalls++;
    assert.equal(new URL(address).origin, 'https://api.deepseek.com');
    assert.equal(options.headers.authorization, 'Bearer ' + env.DEEPSEEK_API_KEY);
    assert.equal(options.redirect, 'manual');
    const request = JSON.parse(options.body);
    const configured = defaultCatalog().models.find(model => model.id === 'deepseek-flash');
    assert.equal(request.model, configured.upstreamModel);
    assert.equal(request.stream, true);
    assert.equal(request.tools, undefined);
    assert.deepEqual(request.messages, [{role:'user',content:'fixture guest prompt'}]);
    return new Response('data: {"choices":[]}\n\ndata: [DONE]\n\n', {
      headers: {'content-type':'text/event-stream'}
    });
  });
  const call = body => handleGuestChat(new Request('https://fixture.invalid/mobile/guest/chat',{
    method:'POST', body:JSON.stringify(body)
  }),env);
  const messages=[{role:'user',content:'fixture guest prompt'}];
  assert.equal((await call({model:'other-model',messages})).status,400);
  assert.equal((await call({messages:[{role:'tool',content:'not a user message'}]})).status,400);
  assert.equal((await call({messages:[{role:'user',content:'x'.repeat(33000)}]})).status,413);
  for (let turn=0;turn<65;turn++) {
    const result = await call({messages});
    assert.equal(result.status,200,await result.clone().text());
    assert.match(result.headers.get('content-type'),/text\/event-stream/);
    assert.equal(result.headers.get('cache-control'),'no-store');
    const body=await result.text();
    assert.ok(!body.includes(env.DEEPSEEK_API_KEY));
  }
  assert.equal(upstreamCalls,65);
  assert.equal(sqlite.prepare("SELECT count(*) n FROM sqlite_master WHERE name IN ('sessions','tochat_turns','tochat_requests','usage_log')").get().n,0);
});

test('the web guest route requires a trusted relay and throttles only valid guest requests',async t=>{
  const {sqlite,env}=fixture();
  t.after(()=>sqlite.close());
  sqlite.exec('CREATE TABLE auth_flow_limits (id TEXT PRIMARY KEY, window INTEGER NOT NULL, total INTEGER NOT NULL)');
  t.mock.timers.enable({apis:['Date'],now:1740000007000});
  const {handleWebGuestChat}=await import('../src/web-guest-chat.js');
  const key='e'.repeat(64), visitor='e'.repeat(63)+'f';
  env.TORA_WEB_GUEST_SECRET=key;
  let requests=0;
  t.mock.method(globalThis,'fetch',async(_url,options)=>{
    requests++;
    const payload=JSON.parse(options.body);
    assert.equal(payload.max_tokens,2048);
    return new Response('data: [DONE]\n\n',{headers:{'content-type':'text/event-stream'}});
  });
  const turn={messages:[{role:'user',content:'web guest fixture'}]};
  const call=(body,{relay=key,id=visitor}={})=>handleWebGuestChat(new Request('https://fixture.invalid/tochat/web-guest/chat',{
    method:'POST',headers:{'x-tora-web-guest-key':relay,'x-tora-web-guest-visitor':id},body:JSON.stringify(body),
  }),env);
  assert.equal((await call(turn,{relay:'0'.repeat(64)})).status,404);
  assert.equal((await call({...turn,tools:[]})).status,400);
  for(let i=0;i<12;i++)assert.equal((await call(turn)).status,200);
  assert.equal((await call(turn)).status,429);
  assert.equal((await call(turn,{id:'a'.repeat(64)})).status,200);
  assert.equal(requests,13);
});
