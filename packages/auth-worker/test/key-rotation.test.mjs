// Channel key rotation: every server feature that uses an official key follows the /admin channel,
// the previous key can be restored with one call, and plaintext never leaves the server.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
import {randomBytes} from 'node:crypto';
import {readOfficialCatalog,handleAdminModels,officialSecret} from '../src/official-model-catalog.js';
import {handleToChat} from '../src/tochat.js';
import {handleDeepSeekSpeech} from '../src/deepseek-speech.js';
import {ensureMobileModelAccess,handleMobileOfficialModels} from '../src/mobile-official-models.js';

const ENV_KEY='env-deepseek-synthetic',NEW_KEY='rotated-deepseek-synthetic',THIRD_KEY='third-deepseek-synthetic';
const IOS_ENV_KEY='env-ios-openai-synthetic',IOS_NEW_KEY='rotated-ios-openai-synthetic';
const MIGRATIONS=['0003_subscriptions.sql','0004_quota_resets.sql','0017_app_store_subscriptions.sql','0019_subscription_promotions.sql','0008_model_access_trials.sql','0010_doubao_work.sql','0011_official_model_catalog.sql'];

function fixture(t){
 const sqlite=new DatabaseSync(':memory:');t.after(()=>sqlite.close());
 sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY); INSERT INTO users VALUES(1); CREATE TABLE auth_flow_limits(id TEXT PRIMARY KEY, window INTEGER, total INTEGER);');
 for(const file of MIGRATIONS)sqlite.exec(readFileSync(new URL('../migrations/'+file,import.meta.url),'utf8'));
 sqlite.prepare('INSERT INTO user_subscription VALUES(?,?,?,?,?,?,?)').run(1,'plus',Date.now()+86400000,500000000,1600000000,7000000000,Date.now());
 const DB={prepare(sql){const bind=(...args)=>({run:()=>({meta:{changes:sqlite.prepare(sql).run(...args).changes}}),first:()=>sqlite.prepare(sql).get(...args)??null,all:()=>({results:sqlite.prepare(sql).all(...args)})});return {...bind(),bind};},
  async batch(statements){sqlite.exec('BEGIN');try{const results=statements.map(statement=>statement.run());sqlite.exec('COMMIT');return results;}catch(e){sqlite.exec('ROLLBACK');throw e;}}};
 const env={DB,DEEPSEEK_API_KEY:ENV_KEY,TORA_IOS_OPENAI_API_KEY:IOS_ENV_KEY,MODEL_CATALOG_ENCRYPTION_KEY:randomBytes(32).toString('base64'),
  TURNSTILE_DEV_BYPASS:'1',ABUSE_ENFORCEMENT_ENABLED:'0',MOBILE_CHINA_RELAY_KEY:'c'.repeat(64),
  MOBILE_APP_ATTEST:{fetch:async()=>new Response(null,{status:204})},IP_COUNTRY:{fetch:async()=>Response.json({country:'SG'})},
  ACCOUNT_EVENTS:{idFromName:key=>key,get:()=>({fetch:async()=>Response.json({allowed:true})})}};
 const tasks=[],ctx={waitUntil(task){tasks.push(task);}};
 // Every upstream call is recorded with the bearer key it carried.
 const sent=[];
 t.mock.method(globalThis,'fetch',async(url,init)=>{
  url=String(url);sent.push({url,key:init?.headers?.authorization?.slice(7)});
  if(url.endsWith('/tools/asr'))return Response.json({text:'转写',duration_ms:10});
  if(url.includes('openai.com'))return new Response(['response.output_text.delta','response.completed'].map(type=>'data: '+JSON.stringify(type==='response.completed'?{type,response:{usage:{input_tokens:3,output_tokens:1,total_tokens:4}}}:{type,delta:'OK'})+'\n\n').join('')+'data: [DONE]\n\n',{headers:{'content-type':'text/event-stream'}});
  return new Response('data: '+JSON.stringify({choices:[{delta:{content:'修复键盘遮挡'},finish_reason:'stop'}],usage:{prompt_tokens:3,completion_tokens:1,total_tokens:4}})+'\n\ndata: [DONE]\n\n',{headers:{'content-type':'text/event-stream'}});
 });
 return {sqlite,env,ctx,tasks,sent};
}
const admin=async(env,path,method,body={})=>{const {revision}=await readOfficialCatalog(env);return handleAdminModels(new Request('https://test/admin/'+path,{method,body:JSON.stringify({...body,revision})}),env);};
const rotate=(env,key,id='deepseek_api_key')=>admin(env,'model-channels/'+id,'PATCH',{apiKey:key});
const rollback=(env,id='deepseek_api_key')=>admin(env,`model-channels/${id}/rollback-key`,'POST');
const wav=()=>{const bytes=new Uint8Array(44);bytes.set(new TextEncoder().encode('RIFF'));bytes.set(new TextEncoder().encode('WAVE'),8);return bytes;};

async function enrollMobile(env,ctx){
 await ensureMobileModelAccess(env.DB);
 const user={id:1,expires_at:Date.now()+600000};
 const call=(path,body,grant)=>handleMobileOfficialModels(new Request('https://api.fixture.invalid/mobile/official-models'+path,{method:body===undefined?'GET':'POST',
  headers:{authorization:'Bearer session-one',...(grant?{'x-tora-ios-model-grant':grant}:{}),...(path==='/chat/completions'?{'x-tochat-mode':'chat','x-tochat-message-id':crypto.randomUUID(),'x-tochat-request-id':crypto.randomUUID()}:{})},
  body:body===undefined?undefined:JSON.stringify(body)}),env,ctx,user);
 const {challenge}=await(await call('/challenge',{})).json();
 const {grant}=await(await call('/attest',{challenge,keyId:'a'.repeat(43)+'=',attestation:'Zml4dHVyZQ=='})).json();
 return {call,grant};
}

/** Drive all four consumers once and return the bearer key each one sent upstream. */
async function keysUsed(f,mobile){
 f.sent.length=0;
 const chat=await handleToChat(new Request('https://test/tochat/v1/chat/completions',{method:'POST',headers:{'x-tochat-mode':'chat','x-tochat-message-id':crypto.randomUUID(),'x-tochat-request-id':crypto.randomUUID()},body:JSON.stringify({model:'deepseek-flash',messages:[{role:'user',content:'hi'}],max_tokens:64})}),f.env,f.ctx,{id:1});
 assert.equal(chat.status,200);await chat.text();await Promise.all(f.tasks);
 const title=await handleToChat(new Request('https://test/tochat/title',{method:'POST',body:JSON.stringify({model:'deepseek-flash',userText:'手机键盘遮挡输入框'})}),f.env,f.ctx,{id:1});
 assert.equal(title.status,200);
 const form=new FormData();form.set('file',new Blob([wav()],{type:'audio/wav'}),'voice.wav');
 const speech=await handleDeepSeekSpeech(new Request('https://test/tochat/audio/transcriptions',{method:'POST',body:form}),f.env,{id:1});
 assert.equal(speech.status,200);
 const ios=await mobile.call('/chat/completions',{model:'deepseek-v4-pro',messages:[{role:'user',content:'hi'}],max_tokens:64},mobile.grant);
 assert.equal(ios.status,200);await ios.text();await Promise.all(f.tasks);
 const byUse=f.sent.map(({url,key})=>[url.endsWith('/tools/asr')?'speech':url,key]);
 return {chat:byUse[0][1],title:byUse[1][1],speech:byUse[2][1],ios:byUse[3][1],all:byUse};
}

test('without a key stored on the channel every consumer falls back to the environment key',async t=>{
 const f=fixture(t),mobile=await enrollMobile(f.env,f.ctx);
 const used=await keysUsed(f,mobile);
 assert.deepEqual([used.chat,used.title,used.speech,used.ios],[ENV_KEY,ENV_KEY,ENV_KEY,ENV_KEY]);
 assert.equal(await officialSecret(f.env,'TORA_IOS_OPENAI_API_KEY'),IOS_ENV_KEY);
 // Unreadable catalog (e.g. database outage) also falls back instead of failing.
 assert.equal(await officialSecret({...f.env,DB:{prepare(){throw Error('down');}}},'DEEPSEEK_API_KEY'),ENV_KEY);
});

test('rotating the DeepSeek channel key reaches chat, title, speech and iOS at once; rollback restores the old key',async t=>{
 const f=fixture(t),mobile=await enrollMobile(f.env,f.ctx);
 assert.equal((await rotate(f.env,NEW_KEY)).status,200);
 let used=await keysUsed(f,mobile);
 assert.deepEqual([used.chat,used.title,used.speech,used.ios],[NEW_KEY,NEW_KEY,NEW_KEY,NEW_KEY]);

 const back=await rollback(f.env);assert.equal(back.status,200);
 const channel=(await back.json()).channels.find(item=>item.id==='deepseek_api_key');
 assert.equal(channel.previousKeySet,true);assert.equal(channel.managedSecret,true);
 used=await keysUsed(f,mobile);
 assert.deepEqual([used.chat,used.title,used.speech,used.ios],[ENV_KEY,ENV_KEY,ENV_KEY,ENV_KEY]);

 // Rolling back again swaps forward to the rotated key (only one previous key is kept).
 assert.equal((await rollback(f.env)).status,200);
 used=await keysUsed(f,mobile);assert.equal(used.speech,NEW_KEY);
 assert.equal((await rotate(f.env,THIRD_KEY)).status,200);
 assert.equal((await rollback(f.env)).status,200);
 used=await keysUsed(f,mobile);
 assert.deepEqual([used.chat,used.title,used.speech,used.ios],[NEW_KEY,NEW_KEY,NEW_KEY,NEW_KEY]);
});

test('iOS OpenAI key follows a channel named after its variable, and the model list hides models without any key',async t=>{
 const f=fixture(t);
 assert.equal((await admin(f.env,'model-channels','POST',{id:'tora_ios_openai_api_key',name:'iOS OpenAI',url:'https://api.openai.com/v1/responses',protocol:'responses',adapter:'openai',enabled:true,apiKey:IOS_NEW_KEY})).status,200);
 const mobile=await enrollMobile(f.env,f.ctx);f.sent.length=0;
 const response=await mobile.call('/chat/completions',{model:'gpt-6.1-sol',messages:[{role:'user',content:'hi'}],max_tokens:64},mobile.grant);
 assert.equal(response.status,200);await response.text();await Promise.all(f.tasks);
 assert.deepEqual(f.sent.map(item=>item.key),[IOS_NEW_KEY]);
 const listed=async env=>(await(await handleMobileOfficialModels(new Request('https://api.fixture.invalid/mobile/official-models',{headers:{authorization:'Bearer session-one'}}),env,f.ctx,{id:1,expires_at:Date.now()+60000})).json()).models.map(model=>model.id);
 assert.ok((await listed({...f.env,TORA_IOS_OPENAI_API_KEY:''})).includes('gpt-6.1-sol'),'channel key alone is enough');
 assert.ok(!(await listed({...f.env,DEEPSEEK_API_KEY:''})).includes('deepseek-v4-pro'),'no channel key and no env key hides the model');
});

test('admin responses and the audit log never contain a plaintext key or ciphertext; rollback is audited',async t=>{
 const f=fixture(t);
 const responses=[await rotate(f.env,NEW_KEY),await rotate(f.env,THIRD_KEY),await rollback(f.env)];
 const catalogGet=await handleAdminModels(new Request('https://test/admin/official-models'),f.env);
 for(const response of [...responses,catalogGet]){
  assert.equal(response.status,200);const text=await response.text();
  for(const secret of [ENV_KEY,NEW_KEY,THIRD_KEY,'keyCipher','previousKey"','cipher','secretRef'])assert.ok(!text.includes(secret),secret+' leaked');
 }
 const stored=f.sqlite.prepare('SELECT document FROM official_model_catalog').get().document;
 for(const secret of [NEW_KEY,THIRD_KEY])assert.ok(!stored.includes(secret),'stored document holds plaintext');
 const audit=f.sqlite.prepare('SELECT action,detail FROM official_catalog_audit ORDER BY created_at, revision').all();
 for(const secret of [ENV_KEY,NEW_KEY,THIRD_KEY,'cipher'])assert.ok(!JSON.stringify(audit).includes(secret));
 assert.deepEqual(audit.map(row=>row.action),['channels:patch','channels:patch','channels:rollback-key']);
 assert.equal(JSON.parse(audit[2].detail).apiKeyRolledBack,true);
 assert.equal(JSON.parse(audit[0].detail).apiKeyChanged,true);
});

test('rollback is refused without a saved key, at a changed endpoint, on stale revisions and for deleted channels',async t=>{
 const f=fixture(t);
 assert.equal((await rollback(f.env)).status,409);
 assert.equal((await admin(f.env,'model-channels','POST',{id:'custom-api',name:'自定义',url:'https://provider.example.com/v1/chat/completions',protocol:'chat',adapter:'openai',enabled:true,apiKey:'custom-one'})).status,200);
 assert.equal((await admin(f.env,'model-channels/custom-api','PATCH',{url:'https://other.example.com/v1/chat/completions',apiKey:'custom-two'})).status,200);
 const refused=await rollback(f.env,'custom-api');assert.equal(refused.status,409);assert.match((await refused.json()).detail,/不同的 API 地址/);
 assert.equal((await handleAdminModels(new Request('https://test/admin/model-channels/custom-api/rollback-key',{method:'POST',body:JSON.stringify({revision:1})}),f.env)).status,409);
 assert.equal((await handleAdminModels(new Request('https://test/admin/model-channels/custom-api/rollback-key',{method:'GET'}),f.env)).status,405);
 assert.equal((await admin(f.env,'model-channels/custom-api','DELETE')).status,200);
 assert.equal((await rollback(f.env,'custom-api')).status,404);
});

test('a stored key that cannot be decrypted is reported, not silently replaced by the old environment key',async t=>{
 const f=fixture(t);
 assert.equal((await rotate(f.env,NEW_KEY)).status,200);
 const broken={...f.env,MODEL_CATALOG_ENCRYPTION_KEY:randomBytes(32).toString('base64')};
 await assert.rejects(()=>officialSecret(broken,'DEEPSEEK_API_KEY'),/密钥/);
 const form=new FormData();form.set('file',new Blob([wav()],{type:'audio/wav'}),'voice.wav');
 f.sent.length=0;
 assert.equal((await handleDeepSeekSpeech(new Request('https://test/tochat/audio/transcriptions',{method:'POST',body:form}),broken,{id:1})).status,503);
 assert.equal(f.sent.length,0);
});
