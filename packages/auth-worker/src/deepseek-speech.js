import {authLimit,authJSON} from './auth-security.js';
import {officialSecret} from './official-model-catalog.js';

const failure=(detail,status)=>authJSON({detail},status);
async function boundedBody(source, maximum) {
  const reader=source.body?.getReader();
  if(!reader)return new Uint8Array();
  let size=0;const chunks=[];
  try { for (;;) { const {done,value}=await reader.read();if(done)break;size+=value.byteLength;
    if(size>maximum){await reader.cancel();throw Error('TOO_LARGE');} chunks.push(value);
  }} finally { reader.releaseLock(); }
  const data=new Uint8Array(size);let offset=0;for(const chunk of chunks){data.set(chunk,offset);offset+=chunk.byteLength;}return data;
}

export async function handleDeepSeekSpeech(request,env,user) {
  if(!user)return failure('未登录或会话已过期',401);
  if(user.banned)return failure('此账号目前不可用',403);
  if(request.method!=='POST')return failure('Method Not Allowed',405);
  const asr=new URL(request.url).pathname==='/tochat/audio/transcriptions';
  if(!asr&&new URL(request.url).pathname!=='/tochat/audio/speech')return failure('Not Found',404);
  // Same key as the DeepSeek channel in /admin, so a rotated key applies here too (env only as fallback).
  let apiKey;try{apiKey=await officialSecret(env,'DEEPSEEK_API_KEY');}catch{return failure('DeepSeek 语音服务暂不可用，请稍后重试',503);}
  if(!apiKey)return failure('DeepSeek 语音服务暂未配置',503);
  if(!await authLimit(env.DB,`deepseek-speech:${asr?'asr':'tts'}:${user.id}`,asr?60:30))return failure('语音请求过于频繁，请稍后重试',429);
  let body;
  try {
    const bytes=await boundedBody(request,asr?8*1024*1024+65536:65536);
    if(asr){
      const form=await new Request('https://internal/',{method:'POST',headers:{'content-type':request.headers.get('content-type')||''},body:bytes}).formData();
      const file=form.get('file');
      if(!file||typeof file==='string'||file.size<44||file.size>8*1024*1024)return failure('请选择有效的 WAV 或 Ogg Opus 录音，最大 8 MiB',400);
      const header=new Uint8Array(await file.slice(0,12).arrayBuffer());const text=new TextDecoder().decode(header);
      if(!(text.startsWith('RIFF')&&text.slice(8)==='WAVE')&&!text.startsWith('OggS'))return failure('录音格式无效',400);
      body=new FormData();body.set('file',file,text.startsWith('OggS')?'speech.ogg':'speech.wav');
    }else{
      const input=JSON.parse(new TextDecoder().decode(bytes));
      if(typeof input.text!=='string'||!input.text.trim()||[...input.text].length>10000)return failure('朗读文本须为 1 至 10000 个字符',400);
      if(input.voice_id!==undefined&&!['stella','tide'].includes(input.voice_id))return failure('音色无效',400);
      body=JSON.stringify({text:input.text,voice_id:input.voice_id||'stella',format:'wav',filter_markdown:true});
    }
  }catch(error){return failure(error.message==='TOO_LARGE'?'语音请求过大':'语音请求格式无效',error.message==='TOO_LARGE'?413:400);}
  let upstream;
  try{upstream=await fetch(`https://api.deepseek.com/v1/tools/${asr?'asr':'tts'}`,{method:'POST',redirect:'manual',headers:{authorization:`Bearer ${apiKey}`,...(!asr?{'content-type':'application/json'}:{})},body,signal:AbortSignal.any([request.signal,AbortSignal.timeout(190000)])});}
  catch{return failure('DeepSeek 语音连接中断，请重试',502);}
  if(!upstream.ok){
    // An upstream key failure must never invalidate the user's Covey session or reveal the key.
    if(upstream.status===400)return failure('语音内容或格式未通过服务检查',400);
    return failure('DeepSeek 语音服务暂不可用，请稍后重试',upstream.status===429?429:503);
  }
  try{
    const bytes=await boundedBody(upstream,asr?1048576:32*1024*1024);
    const expected=Number(upstream.headers.get('content-length')||0);
    if(expected>0&&expected!==bytes.byteLength)throw Error('TRUNCATED');
    if(asr){const result=JSON.parse(new TextDecoder().decode(bytes));if(typeof result.text!=='string'||result.text.length>32000)throw Error('INVALID');return authJSON({text:result.text,duration_ms:result.duration_ms});}
    if(bytes.byteLength<44||new TextDecoder().decode(bytes.slice(0,4))!=='RIFF'||new TextDecoder().decode(bytes.slice(8,12))!=='WAVE')throw Error('INVALID');
    return new Response(bytes,{headers:{'content-type':'audio/wav','cache-control':'no-store','access-control-allow-origin':'*'}});
  }catch{return failure('语音响应未完整返回，请重试',502);}
}
