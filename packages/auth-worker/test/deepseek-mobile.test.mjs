import {test} from 'node:test';
import assert from 'node:assert/strict';
import {handleDeepSeekSpeech} from '../src/deepseek-speech.js';
import {validateDeepSeekChat,deepSeekChatExtensions} from '../src/deepseek-chat.js';
import {validateToChatBody} from '../src/tochat.js';

const route={url:'https://api.deepseek.com/v1/chat/completions'};
const db={prepare(){return{bind(){return this;},async run(){return{};},async first(){return{total:1};}};}};
const env={DB:db,DEEPSEEK_API_KEY:'server-only-deepseek-fixture'};
const user={id:42,banned:false};
function wav(){const bytes=new Uint8Array(44);bytes.set(new TextEncoder().encode('RIFF'));bytes.set(new TextEncoder().encode('WAVE'),8);return bytes;}
function asr(){const form=new FormData();form.set('file',new Blob([wav()],{type:'audio/wav'}),'voice.wav');return new Request('https://fixture.invalid/tochat/audio/transcriptions',{method:'POST',headers:{authorization:'Bearer tora-session-fixture'},body:form});}
const tts=(body={text:'朗读测试'})=>new Request('https://fixture.invalid/tochat/audio/speech',{method:'POST',body:JSON.stringify(body)});

test('native search, metadata, title and disabled thinking are validated and forwarded',()=>{
 const body={model:'deepseek-flash',thinking:{type:'disabled'},safety_check:{level:'high'},title:{enabled:true},tools:[{type:'deepseek_web_search'},{type:'deepseek_read_url'}],messages:[{role:'latest_reminder',content:'2026-11-14,星期六,,App,中文'},{role:'user',content:'新闻'}]};
 assert.equal(validateDeepSeekChat(body,route).nativeTools,true);
 assert.doesNotThrow(()=>validateToChatBody(body,'chat'));
 const fields=JSON.parse(JSON.stringify({reasoning_effort:'high',...deepSeekChatExtensions(body,route)}));
 assert.equal(fields.thinking.type,'disabled');assert.equal(fields.reasoning_effort,undefined);assert.equal(fields.safety_check.level,'high');assert.equal(fields.title.enabled,true);
 assert.throws(()=>validateDeepSeekChat({...body,tools:[...body.tools,{type:'function',function:{name:'Bash'}}]},route),/联网工具/);
 assert.throws(()=>validateDeepSeekChat(body,{url:'https://other.invalid/v1/chat/completions'}),/不支持/);
 assert.throws(()=>validateDeepSeekChat({...body,messages:[{role:'latest_reminder',content:'bad'}]},route),/元信息/);
});

test('existing non-DeepSeek adaptive thinking is not overridden',()=>{
 const body={model:'claude-sonnet-5-5',thinking:{type:'disabled'},messages:[{role:'user',content:'hello'}]};
 assert.equal(validateDeepSeekChat(body,{url:'https://other.invalid/chat/completions'}).native,false);
 assert.deepEqual(deepSeekChatExtensions(body,{url:'https://other.invalid/chat/completions'}),{});
});

test('ASR uses DeepSeek file-only multipart and server credential',async()=>{
 const previous=globalThis.fetch;
 try{globalThis.fetch=async(url,init)=>{
  assert.equal(url,'https://api.deepseek.com/v1/tools/asr');assert.equal(init.redirect,'manual');
  assert.equal(init.headers.authorization,`Bearer ${env.DEEPSEEK_API_KEY}`);
  assert.deepEqual([...init.body.keys()],['file']);assert.deepEqual(new Uint8Array(await init.body.get('file').arrayBuffer()),wav());
  return Response.json({text:'真实转写协议',duration_ms:1000});
 };
 const response=await handleDeepSeekSpeech(asr(),env,user);assert.equal(response.status,200);assert.equal((await response.json()).text,'真实转写协议');
 }finally{globalThis.fetch=previous;}
});

test('TTS returns WAV bytes with documented voice and markdown filtering',async()=>{
 const previous=globalThis.fetch;
 try{globalThis.fetch=async(url,init)=>{
  assert.equal(url,'https://api.deepseek.com/v1/tools/tts');assert.equal(init.headers.authorization,`Bearer ${env.DEEPSEEK_API_KEY}`);
  assert.deepEqual(JSON.parse(init.body),{text:'朗读测试',voice_id:'stella',format:'wav',filter_markdown:true});
  return new Response(wav(),{headers:{'content-type':'audio/wav'}});
 };
 const response=await handleDeepSeekSpeech(tts(),env,user);assert.equal(response.status,200);assert.equal(response.headers.get('cache-control'),'no-store');assert.deepEqual(new Uint8Array(await response.arrayBuffer()),wav());
 }finally{globalThis.fetch=previous;}
});

test('authentication, bans, missing keys and invalid inputs never call upstream',async()=>{
 const previous=globalThis.fetch;let calls=0;globalThis.fetch=async()=>{calls++;throw Error('must not call');};
 try{
  assert.equal((await handleDeepSeekSpeech(tts(),env,null)).status,401);
  assert.equal((await handleDeepSeekSpeech(tts(),env,{...user,banned:true})).status,403);
  assert.equal((await handleDeepSeekSpeech(tts(),{DB:db},user)).status,503);
  assert.equal((await handleDeepSeekSpeech(tts({text:'x'.repeat(10001)}),env,user)).status,400);
  assert.equal((await handleDeepSeekSpeech(tts({text:'ok',voice_id:'unknown'}),env,user)).status,400);
  assert.equal(calls,0);
 }finally{globalThis.fetch=previous;}
});

test('upstream key errors cannot expire Covey identity or expose secrets; truncated WAV fails',async()=>{
 const previous=globalThis.fetch;
 try{
  globalThis.fetch=async()=>new Response(env.DEEPSEEK_API_KEY,{status:401});
  const response=await handleDeepSeekSpeech(tts(),env,user);assert.equal(response.status,503);assert.ok(!(await response.text()).includes(env.DEEPSEEK_API_KEY));
  globalThis.fetch=async()=>new Response(wav(),{headers:{'content-length':'100'}});
  assert.equal((await handleDeepSeekSpeech(tts(),env,user)).status,502);
 }finally{globalThis.fetch=previous;}
});
