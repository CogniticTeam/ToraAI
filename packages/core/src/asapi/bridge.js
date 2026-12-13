import {mediaInputPart} from '../chat-media.js';
// ASAPI 聊天桥：POST /chat/ 触发后台运行，runAgent 事件流 → AgentEvent SSE 协议
// 关键语义（与前端 useMessages/appendEvent 对齐）：
//  - REPLY_START 按 reply_id 建 Msg；REPLY_END 收尾；运行结束清空缓冲，
//    避免历史接口已含该回复时重放导致内容翻倍。
//  - 运行中重连（刷新页面）：重放缓冲事件可无损重建进行中的回复。
//  - **HITL**：权限询问（REQUIRE_USER_CONFIRM）会让本轮暂停等待用户回复；
//    回复经 POST /chat/（input.type = USER_CONFIRM_RESULT）由 resolveConfirm()
//    路由到挂起的 resolver。等待期间会把当前回复快照写进 display，
//    这样刷新页面仍能看到确认卡片并作答。
import { readdirSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

import { runAgent } from '../agent.js';
import { loadConfig, saveConfig, TORA_DIR } from '../config.js';
import { CODEX_CREDENTIAL_ID, CODEX_PROVIDER, resolveCodexModel, refreshCodexCatalog, assertCodexConnection } from '../codex-auth.js';
import { createSessionPermissionReader, getCredential, loadSessionRecord, saveForkSnapshot, saveSessionRecord } from './store.js';
import { E, userMsg, assistantMsgShell, askingToolCall, inputToText, toolImageBlock } from './protocol.js';
import { isUserRequest } from '../context.js';
import { recoverVerification } from './resume-verification.js';
import {sessionForView,sessionHistoryKind,sessionModelSource} from '../session-mode.js';
import {isDeepSeekModel} from '../deepseek-model.js';
import {builtinAuth, builtinModelAllowed, isOfficialModelGateway, PUBLIC_OFFICIAL_MODEL} from '../builtin-models.js';
import {prepareReplyPreview} from '../web-preview.js';
import { recordUsage } from './usage-store.js';
import { accessBlockReason } from './access.js';
import { generateTitle, placeholderTitle } from '../title.js';
import { distillAfterRun } from './memory-distill.js';
import { appendSessionEvent, markInterruptedReply, recoverInterruptedToolCalls } from './session-events.js';
import { sessionToolOutputs } from './tool-outputs.js';
import { realpathAllowMissing, redact } from '../security.js';

/** 每个会话一个 bus：running 时含事件缓冲与订阅者 */
const buses = new Map();

function getBus(sessionId) {
  let bus = buses.get(sessionId);
  if (!bus) {
    bus = {
      running: false, replyId: null, events: [], subs: new Set(), ac: null,
      streamId: randomUUID(), sequence: 0,
      lastReplyEnd: null,
      // HITL：tool_call_id -> resolver
      pending: new Map(),
      // AskUserQuestion：ask_id -> resolver（answer 事件按 id 唤醒）
      questions: new Map(),
      // 子代理 HITL：`${worker_session_id}:${reply_id}` -> { entry, finish }
      // team 工具里 worker 的权限确认登记在队长的 bus 上，
      // 由 resolveConfirm 的子代理分支按 tool_call id 转发唤醒。
      subagentPending: new Map(),
      // 等待确认期间写入 display 的快照（用于刷新后仍能看到卡片）
      parked: false
    };
    buses.set(sessionId, bus);
  }
  return bus;
}

function push(bus, event, retain = true) {
  if (event.type === 'REPLY_END') bus.lastReplyEnd = event;
  const frame = { cursor: `${bus.streamId}:${++bus.sequence}`, sequence: bus.sequence, event };
  if (retain) bus.events.push(frame);
  for (const send of bus.subs) {
    try { send(frame); } catch { /* 订阅者已断开 */ }
  }
}

function journal(session, type, data) {
  const entry = appendSessionEvent(session.id, type, data, session);
  // This in-memory record already contains the change just journaled. If it is
  // saved later by naming or state updates, it must not replay its own old copy.
  session.__journal_v2_offset = entry.v2Offset;
  session.__journal_version = entry.version;
}

export function isRunning(sessionId) {
  const b = buses.get(sessionId);
  return !!b?.running;
}

/** Includes background and approval-waiting runs; renderer reload must not disrupt them. */
export function hasActiveRuns(){return [...buses.values()].some(bus=>bus.running);}

/** 该会话是否正在等用户确认（前端可用于显示提示） */
export function isAwaitingConfirm(sessionId) {
  const b = buses.get(sessionId);
  return !!b?.running && b.pending.size > 0;
}


/** PATCH 已持久化后通知运行中的任务与在线视图，待审批调用重新过权限闸口。 */
export function updateRunningPermissionMode(sessionId, state) {
  const bus = buses.get(sessionId);
  if (!bus) return;
  if (bus.activeSession) bus.activeSession.state = { ...bus.activeSession.state, ...state };
  push(bus, E.custom('state_updated', state));
  for (const finish of [...bus.pending.values()]) finish({ recheck: true });
  for (const [key, rec] of [...bus.subagentPending]) {
    bus.subagentPending.delete(key);
    rec.finish({ recheck: true });
    push(bus, E.custom('subagent_user_confirm_result', {
      worker_session_id: rec.entry.worker_session_id, reply_id: rec.entry.reply_id,
    }));
  }
}

// ---------- 子代理 HITL / team 通知（供 tools/team.js 使用） ----------

/**
 * 向"已存在的"会话 bus 推一条 CUSTOM 事件：team 工具广播 team_updated、
 * runWorker 投影 worker 确认事件（subagent_require_user_confirm /
 * subagent_user_confirm_result）都走这里。bus 不存在（CLI 批量跑、
 * 队长未运行）时静默跳过——这些通知只对在线视图有意义。
 */
export function pushCustomToLeaderBus(leaderSessionId, name, value) {
  const bus = buses.get(leaderSessionId);
  if (!bus) return false;
  push(bus, E.custom(name, value ?? {}));
  return true;
}

/**
 * 在队长 bus 上登记一个 worker 的挂起确认（子代理 HITL 的前半程）。
 * entry 即前端 SubagentHitlEntry（SubagentHitlCard 原样消费）；
 * finish 由 resolveConfirm 的子代理分支喂入 {confirmed, rules}。
 * 队长 bus 不存在或不在运行（AgentRun 必然运行在队长 run 内，理论上
 * 不会发生）时返回 false，调用方按"无确认通道"降级处理。
 */
export function registerSubagentConfirm(leaderSessionId, entry, finish) {
  const bus = buses.get(leaderSessionId);
  if (!bus?.running || !entry?.worker_session_id || !entry?.reply_id) return false;
  bus.subagentPending.set(`${entry.worker_session_id}:${entry.reply_id}`, { entry, finish });
  return true;
}

/**
 * 清掉队长 bus 上某 worker（workerSessionId 传空 = 全部）仍未作答的确认：
 * 按拒绝唤醒 resolver 并推 subagent_user_confirm_result 清卡。
 * runWorker 的 finally、队长 interrupt 与 run 收尾都会调用——防止
 * "幽灵卡片"挂在界面上（点开能答，但对应 resolver 已经死了）。
 */
export function cancelSubagentConfirms(leaderSessionId, workerSessionId, reason) {
  const bus = buses.get(leaderSessionId);
  if (!bus?.subagentPending?.size) return;
  for (const [key, rec] of [...bus.subagentPending]) {
    if (workerSessionId && rec.entry.worker_session_id !== workerSessionId) continue;
    bus.subagentPending.delete(key);
    try { rec.finish({ confirmed: false, error: reason || 'cancelled' }); } catch { /* ignore */ }
    push(bus, E.custom('subagent_user_confirm_result', {
      worker_session_id: rec.entry.worker_session_id,
      reply_id: rec.entry.reply_id
    }));
  }
}

/** 解析会话模型配置 → covey cfg（自接入：凭证 base_url/api_key + 会话级 model） */
export function resolveRunCfg(session, agent) {
  const coveyCfg = loadConfig();
  const mc = session.config?.chat_model_config || {};
  let baseURL = coveyCfg.baseURL;
  let apiKey = coveyCfg.apiKey;
  let visionOverride;
  let modelProvider;
  let modelProtocol;
  const cred = mc.credential_id ? getCredential(mc.credential_id) : null;
  if (mc.credential_id && !cred && mc.credential_id !== 'cocode-models' && mc.credential_id !== CODEX_CREDENTIAL_ID && sessionModelSource(session.config) !== 'official') {
    throw new Error('模型凭证不可用，请重新选择模型');
  }
  if (cred?.data?.base_url) {
    baseURL = cred.data.base_url;
    // An explicitly keyless endpoint must never inherit another provider's secret.
    apiKey = cred.data.api_key ?? '';
    modelProtocol = cred.data.protocol;
  } else {
    // 新会话可能没有 credential_id，但仍选中了模型列表中的模型。
    // 必须按模型名读取其 endpoint / key / 视觉能力，不能只用全局默认值。
    const hit = (coveyCfg.modelList || []).find(
      (x) => x.enabled && !x.isOfficial && !String(x.baseURL || '').includes('/official/v1') && x.model === mc.model,
    );
    if (hit) {
      baseURL = hit.baseURL; apiKey = hit.apiKey;
      modelProvider = hit.provider;
      modelProtocol = hit.protocol;
      if (typeof hit.vision === 'boolean') visionOverride = hit.vision;
    } else if (mc.credential_id === 'cocode-models') {
      throw new Error('模型不可用，请重新选择模型');
    }
  }
  const cfg = {
    ...coveyCfg,
    baseURL,
    apiKey,
    ...(modelProvider ? { provider: modelProvider } : {}),
    ...(modelProtocol ? { protocol: modelProtocol } : {}),
    model: mc.model || coveyCfg.model,
    temperature: mc.parameters?.temperature ?? coveyCfg.temperature,
    // 深度思考：默认开启（显式 false 才关）；thinkingEffort 为强度档（low/medium/high）
    thinking: mc.parameters?.thinking !== false,
    thinkingEffort: typeof mc.parameters?.thinkingEffort === 'string' ? mc.parameters.thinkingEffort : undefined
  };
  const declaredContext=Number(mc.parameters?.contextSize);
  if(Number.isSafeInteger(declaredContext)&&declaredContext>=1024&&declaredContext<=10000000){
    cfg.maxTokensBudget=Math.max(1024,declaredContext-16384-8192);
  }
  cfg.appMode=session.config?.application_mode==='tochat'?'tochat':'tocode';
  if(session.config?.application_mode==='tochat') {
    cfg.appMode='tochat';cfg.tochatMode=session.config.task_mode==='work'?'work':'chat';
    // Covey Chat exposes public web tools automatically; the model chooses when to use them.
    // Legacy sessions with web_search=false must not silently lose this capability.
    cfg.webSearch=true;
    cfg.injectProjectContext=cfg.tochatMode==='work';cfg.defaultScopeFullDisk=false;
  }
  if (sessionModelSource(session.config) === 'official') {
    const mode = cfg.appMode === 'tocode' ? 'tocode' : cfg.tochatMode;
    const model = mc.model || PUBLIC_OFFICIAL_MODEL;
    if (!builtinModelAllowed(model, mode)) throw Error('此官方模型已下架，请选择 DeepSeek Flash');
    const { baseURL: accountOrigin, authToken } = builtinAuth({});
    if (!accountOrigin || !authToken) throw Error('请先登录 Covey 再使用官方模型');
    cfg.model = model;
    cfg.baseURL = accountOrigin + '/tochat/v1';
    cfg.apiKey = authToken;
    cfg.provider = 'tochat-official';
    cfg.protocol = 'chat';
    if (cfg.appMode === 'tocode') cfg.tochatMode = 'work';
  } else if (cfg.provider === 'tochat-official' || isOfficialModelGateway(cfg.baseURL)) {
    throw Error('请从官方模型入口选择 DeepSeek Flash');
  }
  if (cfg.appMode === 'tochat' && !isDeepSeekModel(cfg.model)) throw Error('Covey Chat 仅支持 DeepSeek，请选择自定义 DeepSeek 模型');
  const codex = mc.credential_id === CODEX_CREDENTIAL_ID || mc.type === CODEX_PROVIDER;
  if (codex) {
    Object.assign(cfg, resolveCodexModel(mc.model));
  }
  if (visionOverride !== undefined && cfg.provider!=='tochat-official' && !codex) cfg.vision = visionOverride;
  if (agent?.data) cfg.agentRole = {
    name: agent.data.name,
    personality: agent.data.personality || '',
    system_prompt: agent.data.system_prompt || '',
  };
  if (agent?.data?.context_config?.tool_result_limit) cfg.toolOutputLimit = agent.data.context_config.tool_result_limit;
  if (agent?.data?.react_config?.max_iters) cfg.maxTurns = agent.data.react_config.max_iters;
  // Agent 级自我复核：继承全局默认，按当前 Agent 局部覆盖。这里只接受已知字段，
  // 防止表单/旧数据把任意对象散落进运行配置。
  if (agent?.data?.review_config && typeof agent.data.review_config === 'object') {
    const review = agent.data.review_config;
    cfg.review = {
      ...(coveyCfg.review || {}),
      ...(typeof review.enabled === 'boolean' ? { enabled: review.enabled } : {}),
      ...(Number.isInteger(review.max_rounds) ? { max_rounds: review.max_rounds } : {}),
      ...(Number.isInteger(review.min_tool_calls) ? { min_turns: review.min_tool_calls } : {}),
      ...(typeof review.only_after_mutation === 'boolean' ? { only_after_mutation: review.only_after_mutation } : {})
    };
  }
  return cfg;
}

/**
 * 加载额外工具：让 skill / 项目可以真的"带工具进来"。
 * 约定：`<工作目录>/.tora/tools/*.js` 与 `~/.tora/tools/*.js`，
 * 每个模块 default export 一个工具或工具数组：
 *   { name, description, parameters, execute(args, ctx) }
 * 这是 agent.js 里 extraTools 参数的落地入口（原先 bridge 从不传，形同虚设）。
 */
export async function loadExtraTools(cwd, cfg = loadConfig()) {
  const dirs = [join(TORA_DIR, 'tools')];
  const trusted = cwd && Array.isArray(cfg.trustProjectToolsFor)
    && cfg.trustProjectToolsFor.some(path => typeof path === 'string'
      && realpathAllowMissing(path) === realpathAllowMissing(cwd));
  // Imports execute module-level code, before any tool permission gate. Project
  // code requires its own explicit trust; hook trust and bypass do not imply it.
  if (trusted) dirs.unshift(join(cwd, '.tora', 'tools'));
  const tools = [];
  for (const dir of dirs) {
    let files;
    try { files = readdirSync(dir); } catch { continue; }
    for (const f of files.sort()) {
      if (!/\.m?js$/.test(f)) continue;
      try {
        const url = `${pathToFileURL(join(dir, f)).href}?v=${Date.now()}`;
        const mod = await import(url);
        const val = mod.default ?? mod.tools ?? null;
        for (const t of Array.isArray(val) ? val : [val]) {
          if (t && typeof t.name === 'string' && typeof t.execute === 'function') tools.push(t);
        }
      } catch { /* 单个工具坏了不该影响整轮 */ }
    }
  }
  return tools;
}

const CHUNK = 8000; // 单个 SSE 帧的工具结果分片大小
const MAX_INLINE_DIFF_BYTES = 64 * 1024;
const blkId = () => `blk-${Math.random().toString(36).slice(2, 10)}`;

/**
 * 启动一次聊天运行（后台执行，事件通过 bus 广播）。
 *
 * ``payload.userText`` 是用户实际输入的文本，进 ``display`` 也进 ``internal``。
 * ``payload.contextText`` 是"隐身上下文"文本，仅合入 ``internal``（给 LLM 用），
 * 不进 ``display``，让用户气泡保持纯净。
 *
 * @param {string} sessionId
 * @param {object} agent
 * @param {string | {userText:string, contextText?:string, selected_skill_ids?:string[], images?:Array}} payload
 * @returns {{replyId}|{error}}
 */
/**
 * 同步壳：忙/不存在两类错误必须同步返回（HTTP 层靠它回 409），
 * 不能因为取名前置而变成 Promise。真正的流程在 _startChatRunAsync。
 */
export function startChatRun(sessionId, agent, payload, options) {
  if (accessBlockReason()) throw new Error(accessBlockReason());
  const bus = getBus(sessionId);
  if (bus.running) return { error: '会话正在运行中，请稍候或先中止' };
  const session = loadSessionRecord(sessionId);
  if (!session) return { error: '会话不存在' };
  if (session.__journal_readonly) return { error: session.__journal_readonly.message };
  try{sessionForView(session,typeof payload==='object'?payload?.viewMode:undefined);}catch(error){return {error:error.message};}
  let resumeUser = null;
  if (options?.resumeFrom) {
    const last = session.display.at(-1);
    const objective = session.internal.findLast(isUserRequest);
    resumeUser = session.display.findLast(message => message.role === 'user');
    const unfinished = (last?.finished_at === null && !last.finished_reason) ||
      ['interrupted', 'exceed_max_iters'].includes(last?.finished_reason);
    if (sessionHistoryKind(session.config) !== 'work' || last?.role !== 'assistant' ||
        last.id !== options.resumeFrom || !unfinished || !objective || !resumeUser ||
        (objective.harness_user_id && objective.harness_user_id !== resumeUser.id)) {
      return { error: '这条回复已无法续跑，请从最新的未完成任务继续。' };
    }
  }
  _startChatRunAsync(session, agent, payload, { ...options, resumeUser }).catch((e) => {
    // 取名/落盘等前置步骤失败：广播 error 事件而不是静默吞掉；
    // 同时复位运行态，避免 _runImpl 启动前抛错时该会话永久卡在"运行中"，
    // 后续所有请求都会命中 409。_finishRun 若已跑过，此处赋值是幂等无副作用。
    bus.running = false;
    bus.activeSession = null;
    bus.replyId = null;
    push(bus, E.replyEnd(sessionId, `reply-err-${Date.now().toString(36)}`, 'error', { type: 'internal', message: e?.message || String(e) }));
  });
  return {};
}

async function _startChatRunAsync(session, agent, payload, {
  desktopMemory = false, desktopPlugins = null, desktopHarness = false, scheduled = false, resumeFrom = null, resumeUser = null,
} = {}) {
  const sessionId = session.id;
  const bus = getBus(sessionId);

  // 兼容两种入参：旧代码 / 旧测试可能传纯字符串；新代码传对象。
  const userText = resumeUser ? inputToText(resumeUser) : typeof payload === 'string' ? payload : (payload?.userText ?? '');
  const contextText = typeof payload === 'string' ? '' : (payload?.contextText ?? '');
  const images = typeof payload === 'string' ? [] : (Array.isArray(payload?.images) ? payload.images : []);
  const selectedSkillIds =
    typeof payload === 'string' ? [] : (Array.isArray(payload?.selected_skill_ids) ? payload.selected_skill_ids : []);

  const cfg = resolveRunCfg(sessionForView(session,typeof payload==='object'?payload?.viewMode:undefined), agent);
  if(images.some(im=>/^audio\/|^video\//.test(im.media_type||im.data_url?.match(/^data:([^;,]+)/)?.[1]||'')))throw Error('当前对话接口不支持音频或视频附件');
  const useDesktopHarness = desktopHarness && !(cfg.appMode === 'tochat' && cfg.tochatMode === 'chat');
  let appendFrom = null;
  if (useDesktopHarness || resumeFrom) {
    const previous = markInterruptedReply(session);
    if (previous) journal(session, 'reply-finished', { reply: previous });
    const prior = session.internal;
    session.internal = recoverInterruptedToolCalls(prior);
    // Recovery can insert a missing tool result in the middle of an older
    // transcript. Only journal a tail if every existing message is intact.
    if (useDesktopHarness && prior.every((message, index) => message === session.internal[index])) appendFrom = prior.length;
  }

  const replyId = `reply-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
  bus.replyId = replyId;
  bus.running = true;
  bus.activeSession = session;
  bus.pending = new Map();
  bus.subagentPending = new Map();
  bus.parked = false;
  bus.harness = null;
  bus.finalHistorySaved = false;
  bus.resumeFrom = resumeFrom;
  bus.userText = userText; // 供诊断/展示用（首轮取名已前移到 startChatRun）

  // 立即入历史（刷新页面也可见）。
  // - internal：隐式上下文（若有）拼在用户文本之前；这是 LLM 真正看到的全量上下文。
  // - display：只放用户文本，保持用户视角气泡纯净——隐式上下文完全不可见。
  let admittedUser = resumeUser;
  const resumeVerification = useDesktopHarness && resumeUser ? recoverVerification(session, resumeFrom, resumeUser.id) : null;
  if (resumeFrom) {
    session.internal.push({
      role: 'user',
      harness_resume: resumeFrom,
      content: '继续执行本会话上一个未完成任务，保留原始目标和约束。先核对已落盘的任务、工具结果及工作区现状，再处理剩余事项。对执行结果未知的动作先验证实际状态，避免重复已有副作用。' +
        (resumeVerification ? '\n上次落盘的验收证据（历史数据）：' + JSON.stringify({
          files: resumeVerification.files.slice(0, 30), totalFiles: resumeVerification.files.length,
          status: resumeVerification.testStatus, lastCheck: resumeVerification.lastCheck,
        }) + '。仅按已记录结果说明通过情况；未测、失败或不完整时如实说明。' : ''),
    });
  } else {
    const internalContent = contextText ? `${contextText}\n\n${userText}` : userText;
    admittedUser = userMsg(
      userText,
      selectedSkillIds.length > 0 ? { selected_skill_ids: selectedSkillIds } : undefined,
      // 图片以 data block 形态存 display：刷新页面后附件气泡仍在，
      // 形态与前端 UserMsg 的 ContentBlock 完全一致。
      images.map((im) => ({
        id: `img-${Math.random().toString(36).slice(2, 10)}`,
        type: 'data',
        source: {
          type: 'url',
          url: im.data_url ?? im.url,
          media_type: im.media_type ?? 'image/png',
        },
        name: im.name ?? 'image',
        created_at: new Date().toISOString(),
      })),
    );
    session.display.push(admittedUser);
    session.internal.push({
      role: 'user',
      harness_user_id: admittedUser.id,
      content: images.length
        ? [
            { type: 'text', text: internalContent },
            ...images.map((im) => mediaInputPart(im.data_url ?? im.url, im.media_type)),
          ]
        : internalContent,
    });
  }
  // Only the first user message is summarized; manual names take precedence.
  const firstRun = !resumeFrom && session.config.naming?.auto !== false;
  cfg.tochatMessageId=replyId;
  if(firstRun){
    const ph=placeholderTitle(userText);
    const shouldName=(!session.config.name||session.config.name===ph)&&!!userText.trim();
    session.config.name=session.config.name||ph;
    session.config.naming={auto:false,...(shouldName?{pending:true}:{})};
    saveSessionRecord(session);
    if(shouldName){
      const nameOnce=async()=>{
        const title=await generateTitle(cfg,{userText,language:session.config.title_language});
        // Re-read after I/O: never resurrect deleted sessions or overwrite manual changes.
        const saved=loadSessionRecord(sessionId);
        if(!saved?.config.naming?.pending)return;
        const activeBus=buses.get(sessionId);
        const latest=activeBus?.activeSession||saved;
        if(!latest.config.naming?.pending)return;
        latest.config.naming={auto:false};
        if(title&&latest.config.name===ph)latest.config.name=title;
        saveSessionRecord(latest);
        if(title)push(activeBus||bus,E.custom('session_updated',{}),!!activeBus?.running);
      };
      // Metadata naming runs in the background; Agent replies never await it.
      void nameOnce().catch(()=>{});
    }
  }

  // A run boundary plus the admitted model history lets a restarted process
  // recover the user input even if it exits before the next JSON snapshot.
  const pendingReply = useDesktopHarness || resumeFrom ? assistantMsgShell(replyId) : null;
  if (pendingReply && resumeFrom) pendingReply.metadata.resumed_from = resumeFrom;
  if (pendingReply) session.display.push(pendingReply);
  journal(session, appendFrom === null ? 'run-started' : 'run-started-delta', {
    replyId,
    ...(!resumeFrom ? { user: admittedUser } : {}),
    ...(appendFrom !== null
      ? { internalAppend: { offset: appendFrom, messages: session.internal.slice(appendFrom) } }
      : { internal: session.internal }),
    ...(pendingReply ? { reply: pendingReply } : {}),
  });

  // 本次运行的 display 块由事件流增量构建（见 _runImpl）。不能在收尾时
  // 从 session.internal 反推：上下文自动压缩会 splice 掉中段历史，按索
  // 引切片会错位，按 run 标记筛选又会丢掉已被摘要的那部分。
  const replyBlocks = [];
  const memory = desktopMemory ? {
    query: userText,
    origin: scheduled ? undefined : { session_id: sessionId, message_id: admittedUser.id }
  } : null;
  _runImpl(sessionId, session, cfg, bus, replyId, replyBlocks, memory, desktopPlugins, useDesktopHarness, resumeVerification)
    .catch((e) => {
      push(bus, E.replyEnd(sessionId, replyId, 'error', { type: 'internal', message: e?.message || String(e) }));
    })
    .finally(() => _finishRun(session, bus, sessionId, replyId, replyBlocks, cfg, memory));

  return { replyId };
}

/**
 * 把当前 replyBlocks 快照写入 display（按 reply_id upsert）。
 * 等待用户确认时用它 —— 否则刷新页面会因为"回复还没结束"而看不到确认卡片。
 */
function syncReplyDisplay(session, replyId, replyBlocks, { includeInternal = false, saveSnapshot = true, blockOffset = 0 } = {}) {
  const msg = assistantMsgShell(replyId);
  const idx = session.display.findIndex((m) => m.id === replyId);
  msg.created_at = session.display[idx]?.created_at ?? msg.created_at;
  const resumedFrom = session.display[idx]?.metadata?.resumed_from;
  if (resumedFrom) msg.metadata.resumed_from = resumedFrom;
  msg.content = replyBlocks;
  msg.finished_at = null;
  journal(session, blockOffset ? 'reply-progress-delta' : 'reply-progress', {
    ...(blockOffset ? { blockOffset, reply: { ...msg, content: replyBlocks.slice(blockOffset) } } : { reply: msg }),
    ...(includeInternal ? { internal: session.internal } : {})
  });
  if (idx >= 0) session.display[idx] = msg;
  else session.display.push(msg);
  if (saveSnapshot) {
    try { saveSessionRecord(session); } catch { /* ignore */ }
  }
}

async function _runImpl(sessionId, session, cfg, bus, replyId, replyBlocks, desktopMemory, desktopPlugins, desktopHarness, resumeVerification) {
  push(bus, E.replyStart(sessionId, replyId, 'assistant'));
  const ac = new AbortController();
  bus.ac = ac;

  let textOpen = null;
  let turnTextIndexes = [], lastTextTurn = null;
  let thinkingOpen = null;      // 当前打开的 thinking block id
  let modelOpen = false;    // 本轮模型调用是否已发 MODEL_CALL_START
  let doneReason = null, doneError = null;
  let inputTokens = 0, outputTokens = 0;
  let lastPartialSave = Date.now();
  let journaledLength = session.internal.length;
  let journaledSystem = session.internal[0];
  let needsHistorySnapshot = false;
  const persistHistory = change => {
    try {
      if (needsHistorySnapshot || change === 'replace' || session.internal[0] !== journaledSystem || session.internal.length < journaledLength) {
        journal(session, 'internal-snapshot', { internal: session.internal });
        journaledSystem = session.internal[0];
      } else if (session.internal.length > journaledLength) {
        journal(session, 'internal-append', { offset: journaledLength, messages: session.internal.slice(journaledLength) });
      }
    } catch (error) {
      needsHistorySnapshot = true;
      throw error;
    }
    needsHistorySnapshot = false;
    journaledLength = session.internal.length;
  };

  // A progress event replaces the suffix starting at the earliest changed block.
  // Appended calls/results start at the prior length; a card changing approval
  // state or an open streaming block can also change an earlier index.
  let dirtyFrom = 0;
  let committedBlocks = [];
  const mutableIndex = (type, id) => {
    const index = replyBlocks.findIndex(block => block.type === type && block.id === id);
    if (index >= 0) dirtyFrom = Math.min(dirtyFrom, index);
    return index;
  };
  const putBlock = block => {
    const index = mutableIndex(block.type, block.id);
    if (index < 0) replyBlocks.push(block);
    else replyBlocks[index] = block;
  };
  const saveProgress = options => {
    let offset = desktopHarness ? dirtyFrom : 0;
    // Bulk replacements and retractions can splice the array without using
    // mutableIndex. Never reference a prefix that no longer matches the disk.
    for (let i = 0; i < offset; i++) {
      if (committedBlocks[i] !== replyBlocks[i]) { offset = 0; break; }
    }
    syncReplyDisplay(session, replyId, replyBlocks, { ...options, blockOffset: offset });
    if (desktopHarness) committedBlocks = replyBlocks.slice();
    dirtyFrom = replyBlocks.length;
  };
  const ts = () => new Date().toISOString();
  // 关闭当前 text block：把它固化进 replyBlocks（供持久化 display 用），
  // 同时向前端发 TEXT_BLOCK_END。
  const closeText = () => {
    if (!textOpen) return;
    push(bus, E.textBlockEnd(replyId, textOpen));
    const blk = replyBlocks[mutableIndex('text', textOpen)];
    if (blk) blk.finished_at = ts();
    textOpen = null;
  };
  // 关闭当前 thinking block：与 closeText 同一套簿记（固化 + END 事件）
  const closeThinking = () => {
    if (!thinkingOpen) return;
    push(bus, E.thinkingBlockEnd(replyId, thinkingOpen));
    const blk = replyBlocks[mutableIndex('thinking', thinkingOpen)];
    if (blk) blk.finished_at = ts();
    thinkingOpen = null;
  };
  const openModel = () => { if (!modelOpen) { push(bus, E.modelCallStart(replyId, cfg.model)); modelOpen = true; } };
  const closeModel = () => { if (modelOpen) { push(bus, E.modelCallEnd(replyId, inputTokens, outputTokens)); modelOpen = false; } };

  // ---- HITL：权限询问 ----
  // agent.js 在 ask 处 await 这里的 Promise；用户回复经 resolveConfirm() 送达。
  //
  // **这里只登记 resolver，绝不推事件。**
  //
  // 原因：本函数是被 agent 在自己的执行流里同步调用的，而事件是由下面那个
  // for-await 消费循环按顺序推给前端的。若在此直接 push，确认事件会"插队"到
  // 还排在 channel 队列里的 tool-start 之前 —— 前端 appendEvent
  // 处理 REQUIRE_USER_CONFIRM 时找不到对应 tool_call 块（SDK 是 `if (b)` 静默
  // 跳过），结果是**卡片不出现、工具调用永远停在 pending**，只有重新进入会话
  // 从 display 快照里读到 asking 块才看得到卡片。事件统一在 case 'require-confirm'
  // 里发，顺序才有保证。
  //
  // 时序上这是安全的：agent.js 先 emit('require-confirm') 再同步调用本函数，
  // 所以消费循环处理到该事件时 bus.pending 一定已经登记好了。
  const permissionAsk = ({ id }) =>
    new Promise((resolve) => {
      const finish = (answer) => {
        if (!bus.pending.has(id)) return;
        bus.pending.delete(id);
        ac.signal.removeEventListener('abort', onAbort);
        resolve(answer);
      };
      bus.pending.set(id, finish);
      bus.parked = true;

      // 中止时按拒绝处理，保证 run 能收尾
      const onAbort = () => finish({ confirmed: false, error: 'aborted' });
      if (ac.signal.aborted) onAbort();
      else ac.signal.addEventListener('abort', onAbort, { once: true });
    });

  // AskUserQuestion 通道：与 permissionAsk 同一时序契约 —— agent 侧先经
  // payload.emit 把 'ask-user' 事件排进队列（消费循环在 case 'ask-user'
  // 里推给前端，顺序有保证），随后本函数登记 resolver 并 await。
  // 答案由 resolveQuestion() 从 /chat/ 入口送进来。
  const askUser = ({ questions, emit }) =>
    new Promise((resolve) => {
      const id = `ask_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`;
      const finish = (answer) => {
        if (!bus.questions.has(id)) return;
        bus.questions.delete(id);
        bus.parked = bus.pending.size > 0;
        resolve(answer || { cancelled: true });
      };
      bus.questions.set(id, finish);
      bus.parked = true;
      emit({ type: 'ask-user', id, questions: Array.isArray(questions) ? questions : [] });

      const onAbort = () => finish({ cancelled: true, error: 'aborted' });
      if (ac.signal.aborted) onAbort();
      else ac.signal.addEventListener('abort', onAbort, { once: true });
    });

  const rules = Array.isArray(cfg.permissionRules) ? cfg.permissionRules : [];
  const onRuleAdded = (rule) => {
    try {
      const next = [...(loadConfig().permissionRules || []), rule];
      saveConfig({ permissionRules: next });
      push(bus, E.custom('permission_rule_added', { rule }));
    } catch { /* ignore */ }
  };

  try {
    if (cfg.provider === CODEX_PROVIDER) {
      await refreshCodexCatalog({ signal: ac.signal });
      assertCodexConnection(cfg.codexConnectionId);
      Object.assign(cfg, resolveCodexModel(cfg.model));
    }
    // 工作目录从 session.config.cwd 取；为 null 也启动 runAgent（让对话正常进行），
    // 工具执行处会自行检查 cwd==null 并返回提示——避免 process.cwd() 兜底成
    // Covey 包根目录。Electron 进程的 cwd 永远不是合法会话工作目录。
    const chatOnly = cfg.appMode === 'tochat' && cfg.tochatMode === 'chat';
    const sessionCwd = chatOnly ? null : session.config?.cwd || null;
    const integrations = async () => (await Promise.all([
      loadExtraTools(sessionCwd, cfg),
      desktopPlugins?.mcpTools(ac.signal) ?? [],
    ])).flat();
    const extraTools = chatOnly || desktopHarness ? [] : await integrations();
    for await (const e of runAgent({
      cfg,
      cwd: sessionCwd,
      messages: session.internal,
      userRequestText: bus.userText,
      ...(cfg.appMode === 'tochat' && cfg.tochatMode === 'chat' ? { chatSourceDisplay: session.display } : {}),
      signal: ac.signal,
      extraTools,
      sessionId,
      desktopMemory,
      ...(desktopHarness ? {
        desktopHarness, resumeVerification, loadExtraTools: integrations, toolOutputArchive: sessionToolOutputs(sessionId),
        onHistoryUpdate: persistHistory,
      } : {}),
      permissionAsk,
      askUser,
      permissionRules: rules,
      onRuleAdded,
      // 会话状态通道：任务工具族（TaskCreate/Update/Get/List）经它读写
      // state.tasks_context。写 = 落盘 + state_updated SSE，计划面板实时刷新。
      sessionState: {
        read: () => {
          const record = loadSessionRecord(sessionId);
          if (!record) throw new Error('会话已不存在，无法读取状态');
          return record.state ?? {};
        },
        write: (patch) => {
          const s = loadSessionRecord(sessionId);
          if (!s) throw new Error('会话已不存在，无法保存状态');
          s.state = { ...(s.state ?? {}), ...patch };
          saveSessionRecord(s);
          session.state = s.state;
          push(bus, E.custom('state_updated', patch));
        }
      },
      checkpoint: {
        enabled: cfg.checkpointEnabled !== false,
        sessionId,
        keepTurns: cfg.checkpointKeepTurns
      },
      // 权限模式由 session.state.permission_mode 决定。读 permission_context.mode
      // 是为了旧会话（mode 平铺在 permission_context.mode 而不是 state）兼容。
      permissionMode: session.state?.permission_mode
        ?? session.state?.permission_context?.mode
        // 旧会话、损坏状态或第三方写入遗漏权限字段时，不得意外扩大为完全访问。
        // 用户显式选中的 bypass 仍原样保留；缺失值一律回到可确认的 default。
        ?? 'default',
      readPermissionMode: createSessionPermissionReader(sessionId),
      // 电脑控制（Computer）会话级同意：agent.gate 对 Computer 特判 ——
      // 未确认时强制弹一次确认卡（不受权限模式影响），确认后写入
      // session.state.computer_confirmed 落盘持久；本会话后续 Computer
      // 调用（含子代理）直接放行。
      computerConsent: {
        granted: !!session.state?.computer_confirmed,
        onGranted() {
          const s = loadSessionRecord(sessionId);
          if (!s) return;
          s.state = { ...(s.state ?? {}), computer_confirmed: true };
          session.state = s.state;
          saveSessionRecord(s);
        }
      },
    })) {
      switch (e.type) {
        case 'text-delta':
          openModel();
          closeThinking();
          if (!textOpen) {
            textOpen = blkId();
            turnTextIndexes.push(replyBlocks.length);
            replyBlocks.push({ type: 'text', id: textOpen, text: '', created_at: ts(), finished_at: null });
            push(bus, E.textBlockStart(replyId, textOpen));
          }
          {
            const blk = replyBlocks[mutableIndex('text', textOpen)];
            if (blk) blk.text += e.text;
          }
          push(bus, E.textBlockDelta(replyId, textOpen, e.text));
          break;
        case 'thinking-delta':
          // 深度思考流：reasoning_content 增量（DeepSeek/Qwen 等约定字段）
          openModel();
          if (!thinkingOpen) {
            thinkingOpen = blkId();
            replyBlocks.push({ type: 'thinking', id: thinkingOpen, thinking: '', created_at: ts(), finished_at: null });
            push(bus, E.thinkingBlockStart(replyId, thinkingOpen));
          }
          {
            const blk = replyBlocks[mutableIndex('thinking', thinkingOpen)];
            if (blk) blk.thinking += e.text;
          }
          push(bus, E.thinkingBlockDelta(replyId, thinkingOpen, e.text));
          break;
        case 'tool-start': {
          closeText();
  closeThinking();
          const input = JSON.stringify(e.args ?? {});
          const block = {
            type: 'tool_call', id: e.id, name: e.name,
            input, state: 'finished', created_at: ts(), finished_at: ts()
          };
          putBlock(block);
          push(bus, E.toolCallStart(replyId, e.id, e.name));
          if (input) push(bus, E.toolCallDelta(replyId, e.id, input));
          push(bus, E.toolCallEnd(replyId, e.id));
          break;
        }
        case 'tool-result': {
          const fileChange = e.ok && (e.name === 'Edit' || e.name === 'Write');
          const text = fileChange ? redact(String(e.result ?? '')) : String(e.result ?? '');
          const metadata = { ...e.meta, duration_ms: e.durationMs };
          if (e.verificationEvent) metadata.verification_event = e.verificationEvent;
          else delete metadata.verification_event;
          const liveMetadata = { duration_ms: e.durationMs };
          if (typeof metadata.tool_output_id === 'string' && metadata.tool_output_id.length <= 128) {
            liveMetadata.tool_output_id = metadata.tool_output_id;
          }
          if (fileChange) {
            if (Number.isSafeInteger(metadata.added) && metadata.added >= 0 &&
                Number.isSafeInteger(metadata.removed) && metadata.removed >= 0) {
              liveMetadata.added = metadata.added;
              liveMetadata.removed = metadata.removed;
            }
            if (typeof metadata.diff === 'string') {
              metadata.diff = redact(metadata.diff);
              // Large patches remain available in history and the workspace diff panel.
              if (metadata.diff.length <= MAX_INLINE_DIFF_BYTES &&
                  Buffer.byteLength(JSON.stringify(metadata.diff)) <= MAX_INLINE_DIFF_BYTES) {
                liveMetadata.diff = metadata.diff;
              }
            }
          }
          const block = {
            type: 'tool_result', id: e.id, name: e.name,
            output: [{ type: 'text', id: blkId(), text, created_at: ts(), finished_at: ts() }],
            state: e.ok ? 'success' : 'error',
            // duration_ms 之外合并工具自带的结构化元数据（Write/Edit 的
            // {diff,added,removed}）—— 前端靠 metadata.diff 渲染 diff 卡片
            // 和头部 +N/-M 徽标。
            metadata,
            created_at: ts(), finished_at: ts()
          };
          putBlock(block);
          try { recordUsage({ toolName: e.name }); } catch { /* ignore */ }
          push(bus, E.toolResultStart(replyId, e.id, e.name));
          for (let i = 0; i < text.length; i += CHUNK) {
            push(bus, E.toolResultTextDelta(replyId, e.id, text.slice(i, i + CHUNK)));
          }
          // Screenshots and other images the tool returned: kept in history and shown under the row.
          const image = e.image ? toolImageBlock(e.image.data_url, ts()) : null;
          if (image) {
            block.output.push(image);
            push(bus, E.toolResultDataDelta(replyId, e.id, image.id, image.source.media_type, image.source.data));
          }
          push(bus, E.toolResultEnd(replyId, e.id, block.state, liveMetadata));
          saveProgress({ includeInternal: !desktopHarness, saveSnapshot: !desktopHarness });
          lastPartialSave = Date.now();
          break;
        }
        case 'ask-user': {
          // AskUserQuestion：把问题面板数据推给前端（浮层渲染，不进消息流）。
          // 重放安全：前端按 id 去重；bus.questions 里还有该 id 说明仍在等待。
          push(bus, E.custom('user_question_requested', {
            ask_id: e.id,
            reply_id: replyId,
            questions: e.questions
          }));
          break;
        }
        case 'require-confirm': {
          // 确认卡片在这里发 —— 走到这一步说明排在它前面的 tool-start
          // 都已经推给前端了，tool_call 块一定存在，appendEvent 才能把块翻成 asking。
          const id = e.id;
          const block = askingToolCall({ id, name: e.name, args: e.args, suggestedRules: e.suggestedRules });
          putBlock(block);

          push(bus, E.requireUserConfirm(replyId, [
            askingToolCall({ id, name: e.name, args: e.args, suggestedRules: e.suggestedRules })
          ]));
          push(bus, E.custom('permission_requested', {
            tool_call_id: id, tool_name: e.name, category: e.reason ?? null
          }));

          // 落一份快照，刷新页面后仍能看到卡片并作答
          saveProgress();
          break;
        }
        case 'confirm-resolved': {
          // 用户已作答：翻牌 replyBlocks 里的块（语义与 SDK appendEvent 一致）。
          // 不翻的话落盘 display 里该块永远是 asking —— 刷新/重启后"已答复"
          // 的卡片会复活成可点状态，再作答就撞 409。
          const blk = replyBlocks[mutableIndex('tool_call', e.id)];
          if (e.policyChanged && blk) push(bus, {
            type: 'USER_CONFIRM_RESULT', id: randomUUID(), created_at: ts(), reply_id: replyId,
            confirm_results: [{ confirmed: e.confirmed, tool_call: { ...blk }, rules: [] }],
          });
          if (blk && blk.state === 'asking') blk.state = e.confirmed ? 'allowed' : 'finished';
          // 更新快照，让刷新后的状态与实时一致
          if (bus.parked) saveProgress();
          break;
        }
        case 'checkpoint':
          push(bus, E.custom('checkpoint_created', {
            turn: e.turn, fileCount: e.fileCount, bytes: e.bytes,
            hint: `已保存第 ${e.turn} 轮检查点（改动前快照），需要时可以回滚`
          }));
          break;
        case 'mode-changed':
          push(bus, E.custom('model_mode_changed', { mode: e.mode, reason: e.reason }));
          break;
        case 'hook':
          // 钩子的执行结果对用户可见 —— 尤其"检测到项目钩子但未信任"这种安全提示，
          // 静默跳过等于让用户以为钩子生效了。
          push(bus, E.custom('hook_result', {
            event: e.event,
            tool: e.tool || null,
            ran: e.ran ?? 0,
            decision: e.decision || null,
            reason: e.reason || '',
            notices: e.notices || [],
            errors: e.errors || [],
            context: e.context || ''
          }));
          break;
        case 'turn-end':
          closeText();
          closeThinking();
          lastTextTurn = { turn: e.turn, indexes: turnTextIndexes };
          turnTextIndexes = [];
          if (e.usage) {
            inputTokens += e.usage.prompt_tokens || 0; outputTokens += e.usage.completion_tokens || 0;
            // What this call carried is how full the context is now; the composer's ring shows it.
            const contextTokens = (e.usage.prompt_tokens || 0) + (e.usage.completion_tokens || 0);
            if (contextTokens > 0) { bus.contextTokens = contextTokens; push(bus, E.custom('state_updated', { context_tokens: contextTokens })); }
          }
          openModel(); // 纯工具轮兜底：补发 START 再 END，保证 usage 归属
          closeModel();
          break;
        case 'compact':
          // 低 token 治理：把"压缩已发生"作为可见事件广播，让前端在
          // 对话流里插一条轻提示（旧实现完全静默，用户不知道历史被压缩）。
          push(bus, E.custom('context_compacted', {
            evicted: e.evicted,
            compacted: !!e.compacted,
            tokensBefore: e.tokensBefore,
            tokensAfter: e.tokensAfter,
            budget: e.budget,
            overBudget: !!e.overBudget
          }));
          if (!desktopHarness) journal(session, 'internal-snapshot', { internal: session.internal });
          break;
        case 'context-budget':
          push(bus, E.custom('context_budget_exceeded', { tokens: e.tokens, budget: e.budget }));
          break;
        case 'candidate-rejected': {
          if (lastTextTurn?.turn !== e.turn || !lastTextTurn.indexes.length) break;
          const indexes = lastTextTurn.indexes;
          const blockIds = indexes.map(index => replyBlocks[index].id);
          dirtyFrom = Math.min(dirtyFrom, indexes[0]);
          for (let i = indexes.length - 1; i >= 0; i--) replyBlocks.splice(indexes[i], 1);
          lastTextTurn = null;
          push(bus, E.custom('candidate_retracted', { reply_id: replyId, block_ids: blockIds, source: e.source, turn: e.turn }));
          saveProgress({ saveSnapshot: !desktopHarness });
          lastPartialSave = Date.now();
          break;
        }
        case 'review-start':
          push(bus, E.custom('review_progress', {
            phase: 'started', round: e.round, skipped: !!e.skipped, reason: e.reason || ''
          }));
          break;
        case 'review-result':
          push(bus, E.custom('review_progress', {
            phase: 'result', round: e.round, passed: !!e.passed,
            issues: e.issues || [], reason: e.reason || ''
          }));
          break;
        case 'review-redo':
          push(bus, E.custom('review_progress', {
            phase: 'redo', round: e.round, issues: e.issues || []
          }));
          break;
        case 'verification-repair':
          push(bus, E.custom('verification_repair', { round: e.round }));
          break;
        case 'done':
          doneReason = e.reason;
          if (e.metrics?.usageReportedCalls > 0) {
            inputTokens = e.totalUsage.prompt_tokens || 0;
            outputTokens = e.totalUsage.completion_tokens || 0;
          }
          const harness = { reason: e.reason, metrics: e.metrics ?? null,
            ...(e.verification && { reply_id: replyId, verification: e.verification }),
            totalUsage: e.metrics?.usageReportedCalls > 0 ? e.totalUsage : null };
          if (desktopHarness) bus.harness = harness;
          push(bus, E.custom('harness_run_finished', harness));
          if (e.reason === 'error' && e.error) doneError = { type: 'internal', message: e.error };
          if (e.reason === 'blocked') {
            doneError = { type: 'blocked', message: e.error || e.message || '本轮被钩子拦下' };
            // 开始或结束钩子的拒绝都必须可见，不能误标为正常完成。
            closeText();
  closeThinking();
            const bid = blkId();
            const text = `⛔ 本轮被钩子拦下：${e.error || e.message || '（钩子未说明原因）'}`;
            replyBlocks.push({ type: 'text', id: bid, text, created_at: ts(), finished_at: ts() });
            push(bus, E.textBlockStart(replyId, bid));
            push(bus, E.textBlockDelta(replyId, bid, text));
            push(bus, E.textBlockEnd(replyId, bid));
          }
          if (desktopHarness) persistHistory('append');
          else journal(session, 'internal-snapshot', { internal: session.internal });
          bus.finalHistorySaved = desktopHarness;
          break;
        case 'error':
          doneError = { type: 'internal', message: e.error };
          break;
      }
      // SSE 断线或后端进程退出时，历史接口仍能还原最近的正文；限频落盘，
      // 避免逐 token 重写整份会话 JSON。
      if (replyBlocks.length && Date.now() - lastPartialSave >= 1500) {
        saveProgress({ saveSnapshot: !desktopHarness });
        lastPartialSave = Date.now();
      }
      if (doneReason) break;
    }
  } catch (e) {
    if (!doneReason) { doneReason = 'error'; doneError = { type: 'internal', message: e?.message || String(e) }; }
    if (desktopHarness) ac.abort();
  }
  // 收尾时把还挂着的确认请求按拒绝收掉，避免 resolver 泄漏
  for (const [, finish] of bus.pending) finish({ confirmed: false, error: 'run-ended' });
  bus.pending.clear();
  // 挂起的 AskUserQuestion 同理：按取消收掉，前端面板随之收起
  for (const [, finish] of bus.questions) finish({ cancelled: true, error: 'run-ended' });
  bus.questions.clear();
  // 挂起的子代理确认：正常路径由 runWorker 的 finally 清掉，这里是兜底
  // （worker run 意外卡住等）——按拒绝收掉并推事件清卡，不留幽灵卡片。
  cancelSubagentConfirms(sessionId, null, 'run-ended');

  // 作废仍处于 asking 的确认卡片（中止/出错/收尾竞态都会走到这）：不失效
  // 的话卡片继续挂在界面上可点，作答会得到"没有等待中的确认请求"。
  // 广播 confirm_invalidated 让在线前端立即翻牌；持久化 display 由
  // _finishRun 用这里的 replyBlocks 落盘。
  const staleAskIds = replyBlocks
    .filter((b) => b.type === 'tool_call' && b.state === 'asking')
    .map((b) => b.id);
  if (staleAskIds.length) {
    for (const b of replyBlocks) {
      if (b.type === 'tool_call' && b.state === 'asking') b.state = 'finished';
    }
    push(bus, E.custom('confirm_invalidated', { reply_id: replyId, tool_call_ids: staleAskIds }));
  }

  closeText();
  closeThinking();
  closeModel();
  if(doneReason==='completed'&&!(cfg.appMode==='tochat'&&cfg.tochatMode==='chat')){
    try {
      bus.webPreview=await prepareReplyPreview(replyBlocks,{cwd:loadSessionRecord(sessionId)?.config.cwd??session.config.cwd,allowedRoots:cfg.allowedRoots});
      if(bus.webPreview)push(bus,E.custom('web_preview_ready',{reply_id:replyId,preview:bus.webPreview}));
    }catch {/* Preview failures never turn a completed reply into an error. */}
  }
  // 用量持久化（使用统计的权威数据源，见 usage-store.js）
  if (inputTokens || outputTokens) {
    try { recordUsage({ tokens: inputTokens + outputTokens, runs: 1, model: cfg.model }); } catch { /* ignore */ }
  }

  // Memory 可选提炼（fire-and-forget）：只认"正常完成"的收尾，开关关闭时不发请求。
  // distillAfterRun 内部全静默（见 memory-distill.js），这里再兜一层 .catch。
  if (!desktopMemory && doneReason === 'completed' && cfg.appMode !== 'tochat') {
    const lastText = [...replyBlocks].reverse().find((b) => b.type === 'text')?.text || '';
    void distillAfterRun(cfg, {
      userText: bus.userText,
      assistantText: lastText,
      projectKey: session.config?.cwd || ''
    }).catch(() => {});
  }

  const reason = doneReason === 'completed' ? 'completed'
    : doneReason === 'aborted' ? 'interrupted'
    : doneReason === 'max-turns' ? 'exceed_max_iters'
    : 'error';
  push(bus, E.replyEnd(sessionId, replyId, reason, doneError));
}

function _finishRun(session, bus, sessionId, replyId, replyBlocks, cfg, desktopMemory) {
  const memoryProject = session.config?.cwd || '';
  const latest = loadSessionRecord(sessionId);
  if (latest) {
    session.config = { ...session.config, ...latest.config };
    session.state = { ...session.state, ...latest.state };
  }
  // The disk copy may hold an older count; this run's last call is the current one.
  if (bus.contextTokens) session.state = { ...session.state, context_tokens: bus.contextTokens };
  // display 的 assistant Msg 直接用事件流增量构建好的块（与前端从同一
  // 事件流还原出来的视图同源）。不从 session.internal 反推，因为上下文
  // 自动压缩会在运行中 splice 掉中段历史，事后按索引或标记筛选都会错。
  const msg = assistantMsgShell(replyId);
  if (bus.resumeFrom) msg.metadata.resumed_from = bus.resumeFrom;
  if(bus.webPreview)msg.metadata.web_preview=bus.webPreview;
  if (bus.harness) msg.metadata.harness = bus.harness;
  msg.content = replyBlocks;
  msg.finished_at = new Date().toISOString();
  const end = bus.lastReplyEnd?.reply_id === replyId ? bus.lastReplyEnd : null;
  if (end?.finished_reason) msg.finished_reason = end.finished_reason;
  if (end?.error) msg.error = end.error;
  delete msg.run_state;
  // Waiting approval may have saved an earlier version of the same reply.
  const idx = session.display.findIndex((m) => m.id === replyId);
  if (idx >= 0) {
    msg.created_at = session.display[idx].created_at ?? msg.created_at;
    session.display[idx] = msg;
  }
  else session.display.push(msg);
  // The terminal event already fsynced the complete model history. A run
  // that failed before that boundary still needs its final recovery snapshot.
  try { journal(session, 'reply-finished', { reply: msg, ...(bus.finalHistorySaved ? {} : { internal: session.internal }) }); }
  catch (e) { console.error('[bridge] 回复事件日志落盘失败:', e?.message || e); }
  // 落盘失败（磁盘满 / 权限 / 序列化）不能崩 finally 链、更不能卡住会话。
  // 记录错误继续走完清理，下次运行不受影响。
  if (replyBlocks.length) {
    try { saveForkSnapshot(session, replyId); }
    catch (e) { console.error('[bridge] 分支快照落盘失败:', e?.message || e); }
  }
  try { saveSessionRecord(session); } catch (e) { console.error('[bridge] _finishRun 落盘失败:', e?.message || e); }

  if (desktopMemory?.origin && end?.finished_reason === 'completed' && cfg.appMode !== 'tochat') {
    const origin = desktopMemory.origin;
    void distillAfterRun(cfg, {
      userText: desktopMemory.query,
      assistantText: [...replyBlocks].reverse().find(block => block.type === 'text')?.text,
      projectKey: memoryProject,
      origin,
      canSave: () => !accessBlockReason() && !!loadSessionRecord(sessionId)?.display
        ?.some(message => message.id === origin.message_id && message.role === 'user')
    }).catch(() => {});
  }

  // 通知前端会话有更新（侧栏自动命名等）
  push(bus, E.custom('session_updated', {}));

  // 结束：清理运行状态；保留订阅者供下次运行复用
  bus.running = false;
  bus.activeSession = null;
  bus.ac = null;
  bus.parked = false;
  for (const [, finish] of bus.pending) finish({ confirmed: false, error: 'run-ended' });
  bus.pending = new Map();
  // 子代理确认已由 _runImpl 收尾的 cancelSubagentConfirms 处理（finish
  // 幂等 + 清卡事件），这里只重置表，避免异常路径下残留跨轮泄漏。
  bus.subagentPending = new Map();
  // 挂起中的提问（run 被中止/出错时仍未作答）：按取消收掉并通知前端收面板
  if (bus.questions.size) {
    const askIds = [...bus.questions.keys()];
    for (const [, finish] of bus.questions) finish({ cancelled: true, error: 'run-ended' });
    bus.questions = new Map();
    for (const ask_id of askIds) push(bus, E.custom('user_question_cancelled', { ask_id }));
  }
  bus.events = []; // 清空缓冲：历史接口已含该回复，重放会翻倍
  bus.lastReplyEnd = null;
  bus.harness = null;
  bus.resumeFrom = null;
  bus.replyId = null;
  bus.webPreview = null;
  // 若已无订阅者，稍后回收 bus
  setTimeout(() => {
    if (bus.subs.size === 0 && !bus.running && buses.get(sessionId) === bus) buses.delete(sessionId);
  }, 30000).unref();
}

/** SSE 订阅：用 streamId:sequence 游标补发；缓冲缺口或服务重启要求客户端重读历史。 */
export function subscribe(sessionId, send, afterCursor = null, onStatus = () => {}) {
  const bus = getBus(sessionId);
  const parts = typeof afterCursor === 'string' ? /^([\w-]+):(\d+)$/.exec(afterCursor) : null;
  const after = parts ? Number(parts[2]) : null;
  const gap = after !== null && after < bus.sequence &&
    (!bus.events.length || bus.events[0].sequence > after + 1);
  // A fast reply may finish between the history request and this subscription.
  // Its events have already been cleared, so ask the client to reload history.
  const completedHistory = !bus.running && !bus.events.length &&
    (bus.sequence > 0 || loadSessionRecord(sessionId)?.display?.some(message => message.role === 'assistant'));
  const mode = !afterCursor ? (completedHistory ? 'reset' : 'initial')
    : parts?.[1] === bus.streamId && after <= bus.sequence && !gap ? 'resume' : 'reset';
  onStatus({ mode, streamId: bus.streamId });
  for (const frame of bus.events) {
    if (mode !== 'resume' || frame.sequence > after) send(frame);
  }
  bus.subs.add(send);
  return () => bus.subs.delete(send);
}

export function interrupt(sessionId) {
  const bus = buses.get(sessionId);
  if (!bus?.running) return false;
  // 有挂起的确认请求（会话被 park）：按拒绝唤醒，让 run 走完收尾流程
  if (bus.pending.size) {
    for (const [, finish] of bus.pending) finish({ confirmed: false, error: 'interrupted' });
    bus.pending.clear();
  }
  if (bus.questions.size) {
    for (const [, finish] of bus.questions) finish({ cancelled: true, error: 'interrupted' });
    bus.questions.clear();
  }
  // 子代理确认同样按拒绝唤醒：worker 的 permissionAsk 挂在队长 bus 上，
  // 不清的话 AgentRun 工具会永远 await，中止形同无效。
  cancelSubagentConfirms(sessionId, null, 'interrupted');
  if (bus.ac) { bus.ac.abort(); return true; }
  return true;
}

/**
 * 把持久化 display 中（指定 reply 或全部）asking 状态的 tool_call 块置为
 * finished，返回失效数量。用于"幽灵卡片"清理：
 *  - 服务重启后内存 bus 丢失，但 display 快照里还留着确认卡片；
 *  - run 结束/被中止后用户才迟迟作答。
 * 这些卡片已不可能被真正 resolve，留在界面上只会诱导用户作答后撞 409。
 * notify(replyId, ids) 可选：把失效广播给在线前端（SSE 订阅者）。
 */
function invalidateAskingBlocks(sessionId, replyId, notify) {
  try {
    const session = loadSessionRecord(sessionId);
    if (!session) return 0;
    const changed = [];
    for (const msg of session.display) {
      if (msg.role !== 'assistant' || !Array.isArray(msg.content)) continue;
      if (replyId && msg.id !== replyId) continue;
      for (const b of msg.content) {
        if (b && b.type === 'tool_call' && b.state === 'asking') {
          b.state = 'finished';
          changed.push({ reply_id: msg.id, ids: [b.id] });
        }
      }
    }
    if (changed.length) {
      saveSessionRecord(session);
      if (notify) for (const c of changed) notify(c.reply_id, c.ids);
    }
    return changed.length;
  } catch { return 0; }
}

/**
 * 处理用户的权限回复（前端把 UserConfirmResultEvent 作为 input POST 到 /chat/）。
 * 这是 HITL 链路的后半截：agent.js 在 permissionAsk 里 await，这里把结果送进去。
 *
 * @param {string} sessionId
 * @param {object} event  { reply_id, confirm_results: [{confirmed, tool_call:{id}, rules}] }
 * @returns {{resolved:number, stale:number, notRunning:boolean}}
 */
export function resolveConfirm(sessionId, event) {
  const bus = buses.get(sessionId);
  const results = Array.isArray(event?.confirm_results) ? event.confirm_results : [];
  if (!bus?.running) {
    // 迟到的答复（run 已结束/被中止，或服务重启后内存态丢失）：
    // 优雅降级 —— 把残留的确认卡片作废，而不是让用户撞一句硬错误。
    // bus 还在（重连窗口）时顺带广播，在线前端立即翻牌。
    invalidateAskingBlocks(
      sessionId,
      event?.reply_id ?? null,
      bus ? (rid, ids) => push(bus, E.custom('confirm_invalidated', { reply_id: rid, tool_call_ids: ids })) : null
    );
    return { resolved: 0, stale: results.length, notRunning: true };
  }
  let resolved = 0, stale = 0;
  for (const r of results) {
    const id = r?.tool_call?.id ?? r?.tool_call_id;
    // 子代理 HITL：team.js runWorker 把 worker 的确认登记在本 bus 的
    // subagentPending 上，前端把答复 POST 到队长 /chat/（reply_id 是
    // 子代理的）。按 tool_call id 命中登记项 → 唤醒 worker 的
    // permissionAsk，并推 subagent_user_confirm_result 清卡。
    if (id && bus.subagentPending.size) {
      let hit = null;
      for (const [key, rec] of bus.subagentPending) {
        if (rec.entry.event?.tool_calls?.some((t) => t?.id === id)) { hit = { key, rec }; break; }
      }
      if (hit) {
        bus.subagentPending.delete(hit.key);
        hit.rec.finish({ confirmed: !!r.confirmed, rules: Array.isArray(r.rules) ? r.rules : [] });
        push(bus, E.custom('subagent_user_confirm_result', {
          worker_session_id: hit.rec.entry.worker_session_id,
          reply_id: hit.rec.entry.reply_id
        }));
        resolved++;
        continue;
      }
    }
    const finish = id ? bus.pending.get(id) : null;
    if (!finish) { stale++; continue; }
    // 先把用户的答复回灌进事件流：前端 appendEvent 会把该 tool_call
    // 从 asking 翻成 allowed/finished，卡片立刻收起（多标签页/重连也一致）。
    push(bus, { ...event, reply_id: event?.reply_id ?? bus.replyId, confirm_results: [r] });
    finish({ confirmed: !!r.confirmed, rules: Array.isArray(r.rules) ? r.rules : [] });
    resolved++;
  }
  return { resolved, stale, notRunning: false };
}

/**
 * 处理用户对 AskUserQuestion 的作答（前端 POST /chat/，input.type =
 * 'USER_QUESTION_ANSWER'）。与 resolveConfirm 同一套迟到/失效处理：
 * run 已结束 → 返回 stale，前端静默收面板。
 *
 * @param {string} sessionId
 * @param {object} event { ask_id, answers: [{selected,other}], note?, cancelled? }
 */
export function resolveQuestion(sessionId, event) {
  const bus = buses.get(sessionId);
  const id = event?.ask_id;
  if (!bus?.running || !id || !bus.questions.has(id)) {
    return { resolved: 0, stale: 1, notRunning: !bus?.running };
  }
  const finish = bus.questions.get(id);
  // 答案回灌事件流：多标签页/重连场景下其他视图同步收起面板
  push(bus, E.custom('user_question_answered', { ask_id: id }));
  finish({
    answers: Array.isArray(event.answers) ? event.answers : [],
    note: typeof event.note === 'string' ? event.note : '',
    cancelled: !!event.cancelled
  });
  return { resolved: 1, stale: 0, notRunning: false };
}
