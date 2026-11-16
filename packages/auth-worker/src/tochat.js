import {defaultCatalog,readOfficialCatalog,resolvedModels,channelApiKey} from './official-model-catalog.js';
import {readDoubaoWorkQuota,reserveDoubaoWorkStatements,settleDoubaoWorkStatements,doubaoWorkCost,doubaoWorkFailure} from './doubao-work.js';
import {readHumanVerification,publicHumanVerification,verificationRequired,trialTurnVerified,verifiedTrialStatement} from './human-verification.js';
import {hasModelSubscription} from '../../core/src/model-access.js';
import {readDeepSeekTrial,modelAccessAllowed,modelAccessFailure,reserveTrialStatement} from './model-access.js';
import {validateDeepSeekChat,deepSeekChatExtensions,nativeDeepSeek} from './deepseek-chat.js';
import {DOUBAO_MODEL_ID, AUDIO_MIME_TYPES, VIDEO_MIME_TYPES} from '../../core/src/chat-media.js';
import {generateOfficialTitle} from './tochat-title.js';
import {normalizeTitleLanguage} from '../../core/src/title-rules.js';
import { toResponsesBody, responsesChatStream } from './tochat-responses.js';
import {readAgentQuota,publicQuota,reserveCreditStatement,progressCredit,settleCreditStatement} from './agent-credits.js';
import {modelRates} from './subscription-plans.js';

// Server catalog is authoritative; default metadata only bootstraps a fresh database.
const fallbackCatalog=defaultCatalog();
const fallbackModels=resolvedModels(fallbackCatalog);
const modelConfig=(id,models=fallbackModels)=>Object.hasOwn(models,id)?models[id]:null;
export const toChatModels=(env,quota,catalog=fallbackCatalog)=>Object.entries(resolvedModels(catalog)).map(([id,model])=>({id,name:model.name,provider:model.provider,context:model.context,maxOutput:model.maxOutput,efforts:model.efforts,minimumPlan:model.minimumPlan,allowed:modelAccessAllowed(id,quota,model.minimumPlan),...(id===DOUBAO_MODEL_ID?{workAllowed:quota?.subscription?!!quota.canUseAgent:quota?.doubaoWork?.canUse!==false}:{}),input_modalities:model.inputModalities,modes:model.modes,free:id===DOUBAO_MODEL_ID,rates:model.rates,enabled:model.enabled&&model.channel?.enabled&&!model.channel?.deleted&&(!!model.channel?.keyCipher||!!env[model.secret])&&env.TOCHAT_ENABLED!=='0'}));
const json = (data,status=200) => new Response(JSON.stringify(data),{status,headers:{'content-type':'application/json','access-control-allow-origin':'*','cache-control':'no-store'}});
const fail = (detail,status=400) => json({detail},status);
export function quotaPeriods(now=Date.now()) {
  const shifted = new Date(now+8*3600000);
  const day = shifted.toISOString().slice(0,10);
  const midnight = Date.UTC(shifted.getUTCFullYear(),shifted.getUTCMonth(),shifted.getUTCDate());
  const monday = midnight-((shifted.getUTCDay()+6)%7)*86400000;
  return {day,week:new Date(monday).toISOString().slice(0,10),dailyReset:new Date(midnight+86400000-8*3600000).toISOString(),weeklyReset:new Date(monday+7*86400000-8*3600000).toISOString()};
}
export async function readToChatQuota(db,userId,now=Date.now(),humanVerification={required:false,verified:true,expiresAt:null}) {
  const quota=await readAgentQuota(db,userId,now);
  return {...publicQuota(quota),chatUnlimited:true,trial:await readDeepSeekTrial(db,userId),humanVerification,doubaoWork:await readDoubaoWorkQuota(db,userId,quotaPeriods(now))};
}
export function validateToChatBody(body,kind,models=fallbackModels,mode=kind) {
  if(body?.model==='claude-opus-5')throw Error('Claude Opus 5 已下架，请选择其他官方模型');
  if (!body || !modelConfig(body.model,models) || !Array.isArray(body.messages) || !body.messages.length || body.messages.length>1000) throw Error('模型或消息格式无效');
  if(!modelConfig(body.model,models).enabled)throw Error('此模型已下架');
  if(!modelConfig(body.model,models).modes.includes(mode))throw Error('此模型不支持当前模式');
  const effort=body.reasoning_effort||(models[body.model].efforts.includes('high')?'high':models[body.model].efforts[0]);
  const efforts=modelConfig(body.model,models).efforts||(body.model.startsWith('gpt-6')?['low','medium','high','xhigh','max']:[DOUBAO_MODEL_ID,'gemini-3.8-flash'].includes(body.model)?['low','medium','high','max']:['low','high','max']);
  if (!efforts.includes(effort)) throw Error('此模型不支持该思考强度');
  if (body.tools && (!Array.isArray(body.tools)||body.tools.length>100)) throw Error('工具格式无效');
  const deepseek=validateDeepSeekChat(body,modelConfig(body.model,models));
  if(modelConfig(body.model,models).adapter==='ark'&&body.thinking!==undefined&&(!['enabled','disabled'].includes(body.thinking?.type)||Object.keys(body.thinking).some(key=>key!=='type')))throw Error('思考模式无效');
  if (kind==='chat' && !deepseek.nativeTools && (body.tools||[]).some(tool=>!['WebSearch','WebFetch','generate_image'].includes(tool?.function?.name))) throw Error('聊天模式只允许联网搜索工具');
  let images=0,media=0;
  const clean=JSON.parse(JSON.stringify(body));
  for(const message of clean.messages) {
    if(!['system','user','assistant','tool',...(deepseek.native?['latest_reminder']:[])].includes(message.role)) throw Error('消息角色无效');
    if(Array.isArray(message.content)) for(const part of message.content) {
      if(part.type==='image_url') {
        if(modelConfig(body.model,models).inputModalities&&!modelConfig(body.model,models).inputModalities.includes('image'))throw Error('此模型不支持图片输入');
        if(message.role!=='user') throw Error('图片必须放在用户消息中');
        const url=part.image_url?.url;
        if(typeof url!=='string'||!/^data:image\/(?:png|jpeg|gif|webp);base64,/i.test(url)) throw Error('请通过附件上传图片');
        if(url.length>45*1024*1024) throw Error('图片过大');
        if(++images>20) throw Error('单次最多20张图片');
        part.image_url.url='[image]';
      } else if(['input_audio','input_video'].includes(part.type)) {
        if(message.role!=='user')throw Error('音频和视频必须放在用户附件中');
        if(modelConfig(body.model,models).adapter!=='ark'||!modelConfig(body.model,models).inputModalities.includes(part.type==='input_audio'?'audio':'video'))throw Error('此模型不支持音频和视频附件');
        const audio=part.type==='input_audio',field=audio?'audio_url':'video_url',url=part[field];
        const match=typeof url==='string'&&url.match(/^data:([^;,]+);base64,([A-Za-z0-9+/]+={0,2})$/);
        if(!match||!(audio?AUDIO_MIME_TYPES:VIDEO_MIME_TYPES).includes(match[1]))throw Error('请上传受支持的音频或视频附件');
        if(match[2].length>(audio?10:20)*1024*1024*4/3+4)throw Error('音频最大 10 MB，视频最大 20 MB');
        if(++media>4)throw Error('单次最多 4 个音频或视频附件');
        part[field]='[media]';
      } else if(part.type!=='text') throw Error('附件格式不受支持');
    }
  }
  // UTF-8 byte count is a conservative text-token bound, plus chat framing.
  const inputBound=new TextEncoder().encode(JSON.stringify({messages:clean.messages,tools:clean.tools})).length+32768*(images+media)+128*clean.messages.length+512;
  const output=Math.min(modelConfig(body.model,models).maxOutput,Math.max(256,Number.isFinite(Number(body.max_tokens))?Math.floor(Number(body.max_tokens)):8192));
  return {effort,inputBound,output};
}
export async function reserveToChat(db,params) {
  const {userId,messageId,requestId,kind,fingerprint,reserved,now=Date.now()}=params;
  const p=quotaPeriods(now);
  const credit=params.credit;
  await db.batch([
    ...(params.priceStatement?[params.priceStatement]:[]),
    ...(params.doubaoWork?reserveDoubaoWorkStatements(db,{userId,messageId,requestId,day:p.day,fingerprint:params.doubaoWork.fingerprint,now,cost:params.doubaoWork.cost}):[]),
    ...(params.verifiedSessionHash?[verifiedTrialStatement(db,userId,messageId,params.verifiedSessionHash,now)]:[]),
    ...(params.trial?[reserveTrialStatement(db,{userId,messageId,fingerprint:params.trial.fingerprint,now})]:[]),
    ...(credit?[reserveCreditStatement(db,{userId,requestId,now,...credit})]:[]),
    db.prepare('INSERT INTO tochat_turns(user_id,message_id,day,kind,fingerprint,created_at) VALUES(?,?,?,?,?,?) ON CONFLICT(user_id,message_id) DO NOTHING').bind(userId,messageId,p.day,kind,fingerprint,now),
    db.prepare("UPDATE tochat_turns SET state='active',current_request=?,rounds=rounds+1 WHERE user_id=? AND message_id=? AND kind=? AND fingerprint=? AND (state IN ('new','waiting_tools') OR (kind='work' AND state='done')) AND rounds<?").bind(requestId,userId,messageId,kind,fingerprint,kind==='chat'?6:120),
    db.prepare('INSERT INTO tochat_requests(user_id,request_id,message_id,day,week,kind,charged,created_at) VALUES(?,?,?,?,?,?,?,?)').bind(userId,requestId,messageId,p.day,p.week,kind,kind==='work'?reserved:0,now),
  ]);
}
export function totalUsage(usage) {
  if(Number.isFinite(usage?.total_tokens)&&usage.total_tokens>=0) return Math.ceil(usage.total_tokens);
  if(Number.isFinite(usage?.prompt_tokens)&&Number.isFinite(usage?.completion_tokens)) return Math.ceil(usage.prompt_tokens+usage.completion_tokens);
  return null; // completion_tokens already includes DeepSeek reasoning tokens.
}
export async function settleToChat(db,params) {
  const {userId,requestId,messageId,usage,failed=false,unknown=false,tools=[]}=params;
  const tokens=totalUsage(usage);
  await db.batch([
    ...(params.creditStatement?[params.creditStatement]:[]),
    ...(params.doubaoWork?settleDoubaoWorkStatements(db,{userId,messageId,requestId,failed,unknown:unknown||tokens===null}):[]),
    ...(params.trial&&failed?[db.prepare('DELETE FROM model_trial_turns WHERE user_id=? AND message_id=? AND EXISTS(SELECT 1 FROM tochat_turns WHERE user_id=? AND message_id=? AND current_request=? AND rounds=1)').bind(userId,messageId,userId,messageId,requestId)]:[]),
    db.prepare("UPDATE tochat_requests SET charged=CASE WHEN ? THEN 0 WHEN kind='work' AND ? IS NOT NULL THEN ? ELSE charged END,status=?,finished_at=? WHERE user_id=? AND request_id=? AND status='pending'").bind(failed?1:0,tokens,tokens,failed?'failed':unknown||tokens===null?'unknown':'settled',Date.now(),userId,requestId),
    db.prepare("UPDATE tochat_turns SET state=?,expected_tools=?,counted=CASE WHEN ? AND rounds=1 THEN 0 ELSE counted END WHERE user_id=? AND message_id=? AND current_request=? AND state='active'").bind(failed?'failed':tools.length&&!unknown?'waiting_tools':'done',JSON.stringify(tools),failed?1:0,userId,messageId,requestId),
  ]);
}
export async function handleToChat(request,env,ctx,user) {
  if(!user) return fail('请先登录',401);
  if(user.banned) return fail('账户已被封禁',403);
  const path=new URL(request.url).pathname;
  let catalog;try{catalog=await readOfficialCatalog(env);}catch{return fail('模型配置暂不可用，请稍后重试',503);}
  const models=resolvedModels(catalog);
  const humanState=await readHumanVerification(env,request,user.id);
  const humanStatus=publicHumanVerification(humanState);
  if(path==='/tochat/title'&&request.method==='POST'){
    let input;try{const raw=await request.text();if(new TextEncoder().encode(raw).length>4096)return fail('标题输入过大',413);input=JSON.parse(raw);}catch{return fail('标题输入无效');}
    if(!modelConfig(input?.model,models)||typeof input?.userText!=='string'||!input.userText.trim()||input.userText.length>400)return fail('标题输入无效');
    if(input.language!==undefined&&!normalizeTitleLanguage(input.language))return fail('标题语言无效');
    if(!env.ACCOUNT_EVENTS)return fail('标题服务暂不可用',503);
    const gate=env.ACCOUNT_EVENTS.get(env.ACCOUNT_EVENTS.idFromName('titles:'+user.id));
    let permit;try{permit=await (await gate.fetch('https://internal/title-permit',{method:'POST'})).json();}catch{return fail('标题服务暂不可用',503);}
    if(!permit.allowed)return fail('标题请求过于频繁',429);
    const titleQuota=await readToChatQuota(env.DB,user.id,Date.now(),humanStatus);
    if(!models[input.model].enabled)return fail('此模型已下架',403);
    if(!models[input.model].channel?.enabled||models[input.model].channel.deleted||env.TOCHAT_ENABLED==='0')return fail('官方模型暂不可用',503);
    if(!modelAccessAllowed(input.model,titleQuota,models[input.model].minimumPlan))return json(modelAccessFailure(input.model,models[input.model].minimumPlan),403);
    if(input.model==='deepseek-flash'&&!titleQuota.subscription&&humanState.required&&!humanState.verified)return json(verificationRequired(),403);
    const selected=modelConfig(input.model,models);
    // Keep metadata fast on the same configured gateway; never switch the conversation model.
    const fastCandidate=modelConfig('gemini-3.8-flash',models);
    const fast=selected.url.startsWith('https://shuliuyun.com/')&&env.SHULIUYUN_API_KEY&&fastCandidate?.enabled&&fastCandidate.channel?.enabled&&!fastCandidate.channel.deleted&&new URL(fastCandidate.url).origin===new URL(selected.url).origin&&modelAccessAllowed(fastCandidate.id,titleQuota,fastCandidate.minimumPlan)?fastCandidate:selected;
    const namingInput={...input,model:fast===selected?input.model:'gemini-3.8-flash'};
    let namingKey;try{namingKey=await channelApiKey(env,fast.channel);}catch{return fail('标题服务暂不可用',503);}
    const result=await generateOfficialTitle({...env,OFFICIAL_REQUEST_KEY:namingKey},namingInput,{...fast,secret:'OFFICIAL_REQUEST_KEY'});return json(result.data,result.status);
  }
  if(path==='/tochat/quota'&&request.method==='GET') {const quota=await readToChatQuota(env.DB,user.id,Date.now(),humanStatus),models=toChatModels(env,quota,catalog);return json({...quota,catalogRevision:catalog.revision,enabled:models.some(model=>model.enabled),model:'deepseek-flash',models});}
  if(path==='/tochat/v1/models'&&request.method==='GET') return json({data:toChatModels(env,await readToChatQuota(env.DB,user.id,Date.now(),humanStatus),catalog).filter(model=>model.enabled&&model.modes.includes(request.headers.get('x-tora-feature')==='tocode'?'tocode':request.headers.get('x-tochat-mode')==='work'?'work':'chat'))});
  if(path!=='/tochat/v1/chat/completions'||request.method!=='POST') return fail('Not Found',404);
  const kind=request.headers.get('x-tochat-mode');
  const messageId=request.headers.get('x-tochat-message-id');
  const requestId=request.headers.get('x-tochat-request-id');
  if(!['chat','work'].includes(kind)||![messageId,requestId].every(id=>typeof id==='string'&&/^[a-zA-Z0-9_-]{8,100}$/.test(id))) return fail('缺少有效的模式或请求标识');
  const raw=await request.text();
  if(new TextEncoder().encode(raw).length>48*1024*1024) return fail('请求体过大',413);
  let body,checked;
  try{body=JSON.parse(raw);if(request.headers.get('x-tora-feature')==='tocode'&&modelConfig(body?.model,models)&&!models[body.model].modes.includes('tocode'))throw Object.assign(Error('此模型不支持 ToCode'),{status:403});checked=validateToChatBody(body,kind,models,request.headers.get('x-tora-feature')==='tocode'?'tocode':kind);}catch(error){return fail(error.message,error.status||400);}
  const selected=modelConfig(body.model,models);
  if(request.headers.get('x-tora-feature')==='tocode'&&!selected.modes.includes('tocode'))return fail('此模型不支持 ToCode',403);
  let apiKey;try{apiKey=await channelApiKey(env,selected.channel);}catch{return fail('API 渠道密钥暂不可用',503);}
  if(selected.adapter==='ark'&&body.web_search_options&&env.ARK_SERVICES_API_KEY)apiKey=env.ARK_SERVICES_API_KEY;
  if(!apiKey||!selected.channel?.enabled||selected.channel.deleted||env.TOCHAT_ENABLED==='0') return fail('官方模型暂不可用，请稍后重试或在设置中主动切换为自定义模型',503);
  let upstreamBody;
  try{if(selected.protocol==='responses')upstreamBody=toResponsesBody({...body,model:selected.upstreamModel},checked.effort,checked.output,selected.adapter);}catch(error){return fail(error.message);}
  if(upstreamBody&&selected.effortParameter==='none')delete upstreamBody.reasoning;
  if(upstreamBody&&selected.thinking)upstreamBody.thinking=selected.thinking;
  let freeWork=body.model===DOUBAO_MODEL_ID&&kind==='work';
  const lastUser=[...body.messages].reverse().find(m=>m.role==='user');
  if(!lastUser) return fail('缺少用户消息');
  const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(kind==='work'?messageId:JSON.stringify(lastUser.content)));
  const fingerprint=Array.from(new Uint8Array(hash),n=>n.toString(16).padStart(2,'0')).join('');
  if(selected.adapter==='xai'){
    const cacheHash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode('tora:grok:'+user.id));
    upstreamBody.prompt_cache_key=Array.from(new Uint8Array(cacheHash),n=>n.toString(16).padStart(2,'0')).join('');
  }
  // An abandoned stream retains its conservative reservation, never refunds unknown usage.
  await env.DB.batch([
    env.DB.prepare("UPDATE doubao_work_requests SET status='unknown' WHERE user_id=? AND status='pending' AND created_at<?").bind(user.id,Date.now()-300000),
    env.DB.prepare("UPDATE tochat_requests SET status='unknown',finished_at=? WHERE user_id=? AND status='pending' AND created_at<?").bind(Date.now(),user.id,Date.now()-300000),
    env.DB.prepare("UPDATE usage_log SET credit_micro=credit_micro+held_micro,held_micro=0,status='unknown',finished_at=? WHERE user_id=? AND status='pending' AND created_at<?").bind(Date.now(),user.id,Date.now()-300000),
    env.DB.prepare("UPDATE tochat_turns SET state='done' WHERE user_id=? AND state='active' AND current_request IN (SELECT request_id FROM tochat_requests WHERE user_id=? AND status='unknown')").bind(user.id,user.id),
  ]);
  const existing=await env.DB.prepare('SELECT * FROM tochat_turns WHERE user_id=? AND message_id=?').bind(user.id,messageId).first();
  if(existing?.state==='waiting_tools'&&kind==='chat') {
    const expected=JSON.parse(existing.expected_tools||'[]');
    if(!expected.every(id=>body.messages.some(m=>m.role==='tool'&&m.tool_call_id===id))) return fail('缺少对应的联网工具结果');
  }
  const access=await readToChatQuota(env.DB,user.id,Date.now(),humanStatus);
  freeWork=freeWork&&!access.subscription;
  const trial=body.model==='deepseek-flash'&&!hasModelSubscription(body.model,access.subscription,selected.minimumPlan);
  let trialFingerprint;
  if(trial){
    const prior=await env.DB.prepare('SELECT * FROM model_trial_turns WHERE user_id=? AND message_id=?').bind(user.id,messageId).first();
    if(!prior&&!modelAccessAllowed(body.model,access,selected.minimumPlan))return json(modelAccessFailure(body.model,selected.minimumPlan),403);
    if(humanState.required&&!humanState.verified&&!await trialTurnVerified(env.DB,user.id,messageId,humanState.sessionHash))return json(verificationRequired(),403);
    if(prior&&existing?.state!=='waiting_tools')return fail('此体验消息已完成或正在执行，请发送新的消息',409);
    if(existing?.state==='waiting_tools'){
      const expected=JSON.parse(existing.expected_tools||'[]');
      if(!expected.length||!expected.every(id=>body.messages.some(m=>m.role==='tool'&&m.tool_call_id===id)))return fail('缺少对应工具结果',409);
    }
    const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(lastUser.content)));
    trialFingerprint=Array.from(new Uint8Array(hash),n=>n.toString(16).padStart(2,'0')).join('');
  }else if(!modelAccessAllowed(body.model,access,selected.minimumPlan))return json(modelAccessFailure(body.model,selected.minimumPlan),403);
  let freeWorkFingerprint;
  if(freeWork){
    const prior=await env.DB.prepare('SELECT fingerprint FROM doubao_work_turns WHERE user_id=? AND message_id=?').bind(user.id,messageId).first();
    const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(lastUser.content)));
    freeWorkFingerprint=Array.from(new Uint8Array(hash),n=>n.toString(16).padStart(2,'0')).join('');
    if(prior&&(prior.fingerprint!==freeWorkFingerprint||existing?.state!=='waiting_tools'))return fail('此工作消息已完成、正在执行或内容已更改，请发送新消息',409);
    if(existing?.state==='waiting_tools'){const expected=JSON.parse(existing.expected_tools||'[]');if(!prior||!expected.length||!expected.every(id=>body.messages.some(m=>m.role==='tool'&&m.tool_call_id===id)))return fail('缺少对应工具结果',409);}
    if(!access.subscription&&humanState.required&&!humanState.verified&&!await trialTurnVerified(env.DB,user.id,messageId,humanState.sessionHash))return json(verificationRequired(),403);
  }
  const metered=kind==='work'&&!trial&&!freeWork;
  const quota=metered?await readAgentQuota(env.DB,user.id):null;
  const hasAudio=selected.adapter==='ark'&&body.messages.some(message=>Array.isArray(message.content)&&message.content.some(part=>part.type==='input_audio'));
  const inputBound=hasAudio?Math.max(checked.inputBound,new TextEncoder().encode(raw).length):checked.inputBound;
  const billingEnv={AGENT_CREDIT_RATES:JSON.stringify({[body.model]:selected.rates})};
  const rate=metered?modelRates(body.model,inputBound,billingEnv,{audio:hasAudio}):{input:0,cached:0,output:0};
  const available=quota?.availableMicro??Infinity;
  const textRate=metered?modelRates(body.model,inputBound,billingEnv):rate;
  // Custom prices may make cache/audio dearer than text; reserve the largest input rate.
  const inputCost=inputBound*Math.max(rate.input,rate.cached,textRate.input,textRate.cached);
  const output=metered?Math.min(checked.output,Math.floor((available-inputCost)/rate.output)):freeWork?Math.min(checked.output,4096):checked.output;
  if(output<1) return json({detail:quota?.subscription?'官方工作额度已耗尽或无法覆盖当前上下文，请等待滚动窗口释放额度':'请先订阅后使用官方工作模型',quota:quota?publicQuota(quota):null},429);
  const reserved=inputCost+output*rate.output;
  const freeWorkCost=freeWork?doubaoWorkCost(inputBound,output,hasAudio):0;
  try{await reserveToChat(env.DB,{userId:user.id,messageId,requestId,kind,fingerprint,reserved:0,priceStatement:metered?env.DB.prepare('INSERT INTO official_request_prices(user_id,request_id,catalog_revision,rates,created_at) VALUES(?,?,?,?,?)').bind(user.id,requestId,catalog.revision,JSON.stringify(selected.rates),Date.now()):null,doubaoWork:freeWork?{fingerprint:freeWorkFingerprint,cost:freeWorkCost}:null,verifiedSessionHash:(trial||(freeWork&&!access.subscription))&&humanState.required?humanState.sessionHash:null,trial:trial?{fingerprint:trialFingerprint}:null,credit:metered?{model:body.model,feature:request.headers.get('x-tora-feature')==='tocode'?'tocode':'work',reserved}:null});}
  catch(error){if(/DOUBAO_WORK/.test(error.message))return /ID_REUSED/.test(error.message)?fail('此工作消息标识已使用',409):json(doubaoWorkFailure(error.message.match(/DOUBAO_WORK_[A-Z_]+/)?.[0]),429);if(/MODEL_TRIAL/.test(error.message))return json(modelAccessFailure(body.model,selected.minimumPlan),/ID_REUSED/.test(error.message)?409:403);return fail(/LIMIT|SUBSCRIPTION/.test(error.message)?'官方工作额度或并发限制已达到，请等待额度释放':'此消息已经完成、正在执行或标识重复，请勿重复提交',/LIMIT|SUBSCRIPTION/.test(error.message)?429:409);}
  const settle=options=>settleToChat(env.DB,{userId:user.id,messageId,requestId,trial,doubaoWork:freeWork,...options,creditStatement:metered?settleCreditStatement(env.DB,{userId:user.id,requestId,model:body.model,env:billingEnv,hasAudio,...options}):null});
  const abort=new AbortController();
  let upstream;
  try{upstream=await fetch(selected.url,{
    // Workers only supports follow/manual. Reject 3xx below without forwarding the key.
    method:'POST',redirect:'manual',headers:{'content-type':'application/json',authorization:`Bearer ${apiKey}`,...(selected.adapter==='ark'&&body.web_search_options?{'ark-beta-web-search':'true'}:{})},signal:AbortSignal.any([abort.signal,AbortSignal.timeout(300000)]),
    body:JSON.stringify(selected.protocol==='responses'?{...upstreamBody,max_output_tokens:output}:{model:selected.upstreamModel,messages:body.messages.map(({tora_response_items,...message})=>message),tools:body.tools,tool_choice:body.tools?.length?'auto':undefined,...(selected.thinking?{thinking:selected.thinking}:body.model==='deepseek-flash'?{thinking:{type:'enabled'}}:{}),...(selected.effortParameter==='none'?{}:selected.effortParameter==='output_config'?{output_config:{effort:checked.effort}}:{reasoning_effort:body.model==='gemini-3.8-flash'&&checked.effort==='max'?'high':checked.effort}),max_tokens:output,stream:true,stream_options:{include_usage:true},...deepSeekChatExtensions(body,selected)}),
  });}catch{await settle({unknown:true});return fail('官方模型连接失败，请稍后重试',502);}
  if(!upstream.ok){
    await settle({failed:true});
    if(nativeDeepSeek(body.model,selected)&&upstream.status===400){
      const detail=await upstream.text().catch(()=>'');
      if(detail.includes('Content Exists Risk'))return json({code:'content_filter',detail:'输入未通过内容安全检查，请调整后重试。'},400);
    }
    return fail(`官方模型请求失败（HTTP ${upstream.status}）`,upstream.status===429?429:502);
  }
  if(selected.protocol==='responses'){try{upstream=responsesChatStream(upstream,body.model,selected.adapter,selected.adapter==='ark'&&!!body.web_search_options);}catch{await settle({unknown:true});return fail('模型未返回有效的流式响应',502);}}
  const reader=upstream.body.getReader();
  const decoder=new TextDecoder();let buffer='',usage=null,finish='',expected=new Set(),cancelled=false,outputBytes=0,lastProgress=0;
  const stream=new ReadableStream({
    start(controller){
      let broken=false;
      const pump=(async()=>{
        try{for(;;){const{done,value}=await reader.read();if(done)break;
          buffer+=decoder.decode(value,{stream:true});
          const lines=buffer.split('\n');buffer=lines.pop();
          for(const line of lines){if(!line.startsWith('data: '))continue;try{const data=JSON.parse(line.slice(6));if(data.usage)usage=data.usage;
            for(const choice of data.choices||[]){const delta=choice.delta||{};outputBytes+=new TextEncoder().encode((delta.content||'')+(delta.reasoning_content||'')+(delta.tool_calls||[]).map(tool=>tool.function?.arguments||'').join('')).length;if(choice.finish_reason)finish=choice.finish_reason;for(const tool of choice.delta?.tool_calls||[])if(tool.id)expected.add(tool.id);}
          }catch{/* delta fragments are not complete JSON payloads */}}
          if(metered&&Date.now()-lastProgress>=1000){lastProgress=Date.now();await progressCredit(env.DB,user.id,requestId,Math.min(reserved,inputCost+Math.ceil(outputBytes/3)*rate.output));}
          if(buffer.length>1024*1024)throw Error('invalid stream');
          if(!cancelled)controller.enqueue(value);
        }
        }catch{broken=true;if(!cancelled)controller.error(Error('官方模型流式响应中断'));}
        finally{try{await settle({usage,unknown:!usage||cancelled||broken,tools:finish==='tool_calls'?[...expected]:[]});}catch{broken=true;if(!cancelled)controller.error(Error('额度结算暂时失败，请稍后重试'));}if(!cancelled&&!broken)controller.close();}
      })();ctx.waitUntil(pump);
    },
    async cancel(){cancelled=true;abort.abort();await reader.cancel().catch(()=>{});},
  });
  return new Response(stream,{headers:{'content-type':'text/event-stream','cache-control':'no-store','access-control-allow-origin':'*','x-tochat-request-id':requestId}});
}
