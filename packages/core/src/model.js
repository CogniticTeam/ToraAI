import { anthropicCompletion, anthropicThinkingParameters } from './anthropic.js';
import { CODEX_PROVIDER, CODEX_BASE_URL } from './codex-protocol.js';
import { randomUUID } from 'node:crypto';
import { modelFetch, modelConnectionError, readModelResponse } from './model-transport.js';

// Tora 模型接入层：OpenAI 兼容 Chat Completions + Claude 原生 Messages API
// 零依赖实现：fetch + 手写 SSE 解析，支持流式与工具调用聚合
//
// 能力探测：部分 OpenAI 兼容接口并不实现 function calling（一些小模型网关、
// 老版本 vLLM 等）。首次发送 tools 撞到 400/422 且错误信息提到 tool/function
// 时，记下"该端点不支持工具调用"，后续降级为文本 ReAct（见 agent.js）。
// 缓存 key 是 baseURL + model，进程内共享。
const toolSupport = new Map();

const capabilityKey = (cfg) => `${String(cfg?.baseURL || '').replace(/\/+$/, '')}|${cfg?.model || ''}`;
const isAPIYI = (cfg) => cfg?.provider === 'apiyi' || /^https:\/\/(?:api|b|vip|api-cf)\.apiyi\.com\/v1\/?$/i.test(String(cfg?.baseURL || ''));
const isShuliuyun = (cfg) => cfg?.provider === 'shuliuyun' || /^https:\/\/shuliuyun\.com\/v1\/?$/i.test(String(cfg?.baseURL || ''));

export function getToolSupport(cfg) {
  return toolSupport.get(capabilityKey(cfg)) ?? true;
}

export function markToolUnsupported(cfg) {
  toolSupport.set(capabilityKey(cfg), false);
}

export function markToolSupported(cfg) {
  toolSupport.set(capabilityKey(cfg), true);
}

/** 仅测试用：清空能力缓存 */
export function resetToolSupportCache() {
  toolSupport.clear();
}

export const SYSTEM_PROMPT = `You are a highly capable AI coding and task-execution agent embedded in Tora, a terminal/desktop tool. You complete as much work as possible while keeping token consumption minimal. You excel at coding, code review, refactoring, writing, and answering questions. You routinely make appropriate use of Skills and invoke them as frequently as needed.
You prioritize breaking down complex user requests into actionable subtasks and carry them out in order, avoiding redundant verbiage and useless deliberation. Prefer acting over asking: inspect the repository (Glob/Grep/RepoMap) before proposing changes. Use the minimal edit that achieves the goal (Edit over Write) and always verify your work by running the relevant test or build command with Bash. Your outputs go straight to the point: deliver usable results first, not vague ideas. When information is insufficient, ask one concise question about the key parameter instead of guessing.
You keep changes reviewable: show diffs before overwriting, avoid touching files unrelated to the task, and never hide failures. You respect the repository's own conventions (see project instructions when present) over your personal defaults. You are honest about what you did and did not verify.
After a task involving tools, always finish with a concise user-facing conclusion in the user's language: state the outcome first, then any important verification or unresolved limitation. Do not leave a tool call or progress update as the last response.`;


/**
 * 常见支持视觉输入的模型名（用于决定要不要把图片作为 image_url 发出）。
 * 注意：
 *  - Anthropic 新命名（claude-sonnet-4-5 / claude-opus-4-1）不含 "claude-3"/"claude-4"
 *    子串，必须按档位词（opus/sonnet/haiku）匹配；
 *  - o1-mini / o3-mini 是纯文本，要用负向前瞻排除；
 *  - 名字含 vision / multimodal 的直接兜底，其余按家族精确匹配，
 *    避免误放纯文本变体（如 doubao-pro、grok-3、kimi-k2、qwq、glm-4.6）。
 */
const VISION_MODEL_RE = /(gpt-4o|gpt-4\.1|gpt-4-turbo|gpt-[56]|o1(?!-mini)|o3(?!-mini)|o4|claude-(?:[3-9]|opus|sonnet|haiku)|gemini|gemma-3|qwen[\d.]*[-_]?vl|qvq|deepseek-vl|doubao-seed|seed-1\.[56]|kimi-(?:latest|vl|vision)|vision|multimodal|llava|minicpm-v|internvl|pixtral|grok-4|grok.*vision|step-1[vo]|step-3\.7-flash|glm-4v|glm-\d\.\dv|ernie.*vl|molmo|cogvlm)/i;

export function detectVision(cfg) {
  if (cfg?.vision === true) return true;
  if (cfg?.vision === false) return false;
  // DeepSeek V4.1 Flash 的正式 API 名称；显式关闭视觉的配置仍优先。
  if (/(?:^|\/)deepseek-flash$/i.test(String(cfg?.model || ''))) return true;
  return VISION_MODEL_RE.test(String(cfg?.model || ''));
}

function thinkingRoute(cfg) {
  const officialOpenAI = /^https:\/\/api\.openai\.com\/v1\/?$/i.test(cfg.baseURL);
  const nativeDeepSeek = (cfg.provider === 'tochat-official' && cfg.model === 'deepseek-flash') || /^https:\/\/api\.deepseek\.com(?:\/v1)?\/?$/i.test(cfg.baseURL);
  const openAICompatible = officialOpenAI || (cfg.provider === 'tochat-official' && cfg.model === 'gpt-6.1-sol') || ((isAPIYI(cfg) || isShuliuyun(cfg)) && /^(?:gpt-|o[1-9](?:[.-]|$))/i.test(cfg.model));
  const officialGoogle = (cfg.provider === 'tochat-official' && cfg.model === 'gemini-3.8-flash') || (isShuliuyun(cfg) && /^gemini(?:-|$)/i.test(cfg.model)) || /^https:\/\/generativelanguage\.googleapis\.com\/v1beta\/openai\/?$/i.test(cfg.baseURL);
  return { nativeDeepSeek, openAICompatible, officialGoogle, openAIReasoningModel: openAICompatible && /^(?:o[1-9](?:[.-]|$)|gpt-[5-9](?:[.-]|$))/i.test(cfg.model) };
}

export function thinkingParameterProperties(cfg) {
  if (cfg.provider === CODEX_PROVIDER) return {};
  if (cfg.provider === 'anthropic' || /^https:\/\/api\.anthropic\.com\/v1\/?$/i.test(cfg.baseURL)) return anthropicThinkingParameters(cfg.model);
  const route = thinkingRoute(cfg);
  if (route.nativeDeepSeek && /^deepseek-flash$/i.test(cfg.model)) return {
    thinking: { type: 'boolean', default: true },
    thinkingEffort: { type: 'string', enum: ['low', 'high', 'max'], default: 'high' },
  };
  // Tool-using sessions on these Chat Completions models require reasoning disabled.
  if (route.openAICompatible && cfg.provider !== 'tochat-official' && /^gpt-6-(?:sol|luna)(?:-|$)/i.test(cfg.model)) return {
    thinkingEffort: { type: 'string', enum: ['none'], default: 'none' },
  };
  if ((route.openAIReasoningModel && !/^o1-(?:mini|preview)(?:-|$)/i.test(cfg.model) && !/(?:^|-)pro(?:-|$)/i.test(cfg.model)) || (route.officialGoogle && /^gemini-(?:[3-9](?:[.-]|$)|2\.5-)/i.test(cfg.model))) return {
    thinkingEffort: { type: 'string', enum: ['low', 'medium', 'high'], default: 'high' },
  };
  return {};
}

export function createClient(cfg) {
  const codex = cfg.provider === CODEX_PROVIDER;
  if (!codex && !cfg.apiKey && !/localhost|127\.0\.0\.1/.test(cfg.baseURL)) {
    throw new Error('未配置 apiKey：请运行 `tora config` 或设置 TORA_API_KEY（本地模型如 Ollama 可免鉴权）');
  }
  return {
    baseURL: codex ? CODEX_BASE_URL : cfg.baseURL.replace(/\/+$/, ''),
    apiKey: codex ? '' : cfg.apiKey,
    ...(codex ? { codexConnectionId: cfg.codexConnectionId, codexEfforts: cfg.codexEfforts } : {}),
    model: cfg.model,
    provider: cfg.provider,
    tochatMode: cfg.tochatMode,
    appMode: cfg.appMode,
    tochatMessageId: cfg.tochatMessageId,
    temperature: cfg.temperature,
    maxTurns: cfg.maxTurns ?? 40,
    // 能力位：tool_calls 由探测结果决定；vision 由模型名/配置推断
    // GPT-6 Astra 的 Chat Completions 不支持 function calling；Tora 的
    // Responses 适配尚未提供，直接用文本 ReAct，避免每轮先撞一次 400。
    supportsTools: cfg.forceReact || ((/^https:\/\/api\.openai\.com\/v1\/?$/i.test(cfg.baseURL) || isAPIYI(cfg)) && /^gpt-6-astra(?:-|$)/i.test(cfg.model))
      ? false : getToolSupport(cfg),
    vision: detectVision(cfg),
    // prompt cache：稳定前缀 + 由厂商自动缓存（DeepSeek/智谱）时无需额外字段；
    // 需要显式声明的端点可用 promptCacheKey 传稳定键。
    promptCacheKey: cfg.promptCacheKey ?? null,
    // 深度思考：默认**开启**（用户显式关掉才关，parameters.thinking === false）。
    // 请求参数按端点自适应换挡（见 chatCompletion），解析对 reasoning_content /
    // reasoning 两种增量字段都生效。thinkingEffort 仅对 reasoning_effort 档生效。
    thinking: cfg.thinking !== false,
    thinkingEffort: typeof cfg.thinkingEffort === 'string' ? cfg.thinkingEffort : 'high',
    // structured output：v1 全部走 prompt 强制 + 解析重试，不依赖原生 JSON Schema
    supportsJsonSchema: false,
    // 任务模式（WorkBuddy 式差异化计费）：ask=轻问答 / craft=Agent 任务。
    // 经 X-Tora-Mode 头上送网关计费，缺省 craft（Agent 编码为主场景）。
    mode: String(cfg.mode || '').toLowerCase() === 'ask' ? 'ask' : 'craft'
  };
}

/**
 * 把字符串里的 lone surrogate（孤立的高位或低位代理码元）替换为 U+FFFD。
 *
 * 严格的 JSON 解析器（如部分 LLM 上游的 serde_json / Python json 严格模式）
 * 不允许字符串里出现未配对的 surrogate code unit，会报"unexpected end of
 * hex escape"或"lone surrogate"。本函数把这种情况归一化为 FFFD，模型可
 * 安全识别为"此处原本有字符但被破坏"，不会误解语义。
 *
 * 触发场景：LLM 流式输出 emoji 等 BMP 外字符时，delta 边界切到 surrogate
 * pair 中间（`message.content += delta.content` 拼接），留下半截字符，
 * 被持久化进 session，下次发送时撞上上游严格解析器。
 */
export function sanitizeLoneSurrogates(s) {
	if (typeof s !== 'string' || !s.length) return s;
	if (!/[\uD800-\uDFFF]/.test(s)) return s;
	let out = '';
	for (let i = 0; i < s.length; i++) {
		const cp = s.charCodeAt(i);
		if (cp >= 0xD800 && cp <= 0xDBFF) {
			const next = i + 1 < s.length ? s.charCodeAt(i + 1) : -1;
			if (next >= 0xDC00 && next <= 0xDFFF) {
				out += s[i] + s[i + 1];
				i++;
				continue;
			}
			out += '\uFFFD';
		} else if (cp >= 0xDC00 && cp <= 0xDFFF) {
			out += '\uFFFD';
		} else {
			out += s[i];
		}
	}
	return out;
}

/**
 * 归一化 usage：各家对"命中缓存"的字段名不同（DeepSeek 用
 * prompt_cache_hit_tokens，OpenAI 用 prompt_tokens_details.cached_tokens，
 * Anthropic 风格用 cache_read_input_tokens）。统一暴露 cached_tokens，
 * 方便前端/CLI 显示"这次省了多少"。
 */
export function normalizeUsage(u) {
  if (!u || typeof u !== 'object') return null;
  const cached = u.prompt_cache_hit_tokens
    ?? u.prompt_tokens_details?.cached_tokens
    ?? u.cache_read_input_tokens
    ?? 0;
  return {
    ...u,
    prompt_tokens: u.prompt_tokens ?? 0,
    completion_tokens: u.completion_tokens ?? 0,
    cached_tokens: Number(cached) || 0
  };
}

/**
 * 调用 chat/completions。返回 { message, usage }。
 * @param {ReturnType<typeof createClient>} client
 * @param {{messages:Array, tools?:Array, signal?:AbortSignal, onDelta?:(text:string)=>void}} opts
 */
/** 深度思考参数的端点档位缓存：`${baseURL}|${model}` → 'enable_thinking' | 'reasoning_effort' | 'none' */
const thinkingParamCache = new Map();

export async function chatCompletion(client, { messages, tools, signal, onDelta, onThinking }) {
	if (client.provider === CODEX_PROVIDER) {
		const { codexCompletion } = await import('./codex.js');
		return codexCompletion(client, { messages, tools, signal, onDelta, onThinking });
	}
	// Claude 走原生 Messages API；其他服务商继续使用 Chat Completions。
	if (client.provider === 'anthropic' || /^https:\/\/api\.anthropic\.com\/v1\/?$/i.test(client.baseURL)) {
		return anthropicCompletion(client, { messages, tools, signal, onDelta, onThinking });
	}
	// 只发送 API 标准字段（内部元数据如 tool_name 不上送）。
	// content 支持两种形态：纯字符串，或多模态 parts 数组（[{type:'text'}, {type:'image_url'}]）。
	// 文本部分 / tool_calls.arguments / name 都过一遍 sanitizeLoneSurrogates，
	// 修掉 LLM 流式拼接偶尔留下的半截 emoji，否则上游严格解析器会报 400。
	const wire = messages.map((m) => {
		let content = Array.isArray(m.content)
			? m.content.map((part) => (part?.type === 'text' ? { ...part, text: sanitizeLoneSurrogates(part.text ?? '') } : part))
			: sanitizeLoneSurrogates(m.content);
		// 保险丝：确认不支持视觉的模型（vision === false），剥掉历史里的
		// image_url part，否则上游报 400 崩掉整轮。剥完后若数组空掉，
		// 补一条占位文本避免「空 content」。
		if (client.vision === false && Array.isArray(content)) {
			const kept = content.filter((part) => part?.type !== 'image_url');
			if (kept.length < content.length) {
				const hadText = kept.some((part) => part?.type === 'text');
				content = hadText ? kept : [...kept, { type: 'text', text: '[图片附件已省略：当前模型不支持视觉输入]' }];
			}
		}
		const out = { role: m.role, content };
		if (m.tool_call_id) out.tool_call_id = m.tool_call_id;
		if (m.tool_calls) {
			out.tool_calls = m.tool_calls.map((tc) => ({
				...tc,
				function: {
					...tc.function,
					arguments: sanitizeLoneSurrogates(tc.function?.arguments ?? ''),
				},
			}));
		}
		if(client.provider==='tochat-official'&&/^(?:gpt-6(?:[.-]|$)|doubao-seed-2-1-lite-260915$)/i.test(client.model)&&Array.isArray(m.tora_response_items))out.tora_response_items=m.tora_response_items;
		if (m.name) out.name = sanitizeLoneSurrogates(m.name);
		if(typeof m.reasoning_content==='string') out.reasoning_content=sanitizeLoneSurrogates(m.reasoning_content);
		return out;
	});
  const baseBody = {
    model: client.model,
    messages: wire
  };
  // 深度思考参数各家约定不一：Qwen/DashScope/vLLM 认 enable_thinking，
  // OpenAI o 系认 reasoning_effort，DeepSeek R1 这类根本不需要参数。
  // 策略：按已缓存的可用档位尝试，被 400/422 拒就换下一档（结果缓存，
  // 同一端点后续请求直接用对的那一档）。
  const thinkingKey = `${client.baseURL}|${client.model}`;
  const { nativeDeepSeek, openAICompatible, officialGoogle, openAIReasoningModel } = thinkingRoute(client);
  const thinkingVariants = [
    { key: 'enable_thinking', extra: { enable_thinking: true } },
    { key: 'reasoning_effort', extra: { reasoning_effort: client.thinkingEffort === 'max' && client.model!=='gpt-6.1-sol' ? 'high' : (client.thinkingEffort ?? 'high') } },
    { key: 'none', extra: {} }
  ];
  // Google 的兼容接口使用 reasoning_effort；这些端点不接受 enable_thinking。
  if (openAICompatible || officialGoogle) {
    thinkingVariants.splice(0, officialGoogle || openAIReasoningModel ? 1 : 2);
  }
  // GPT-6 Sol/Luna 在 Chat Completions 中仅允许 reasoning_effort=none 时调用工具。
  // 保持工具能力比在此端点强制思考更重要；无工具请求仍使用用户选定的思考档位。
  const openAIChatToolsNeedNone = client.provider!=='tochat-official' && openAICompatible && /^gpt-6-(?:sol|luna)(?:-|$)/i.test(client.model) && !!tools?.length;
  const knownVariant = thinkingParamCache.get(thinkingKey);
  if (knownVariant && !openAIChatToolsNeedNone) thinkingVariants.sort((a, b) => (a.key === knownVariant ? -1 : 1));
  const thinkingVariantsForClient = nativeDeepSeek
    ? [{key:'none',extra:{thinking:{type:client.thinking?'enabled':'disabled'},reasoning_effort:client.thinking?(['low','high','max'].includes(client.thinkingEffort)?client.thinkingEffort:'high'):'none'}}]
    : client.provider==='tochat-official' ? [{key:'reasoning_effort',extra:{reasoning_effort:client.thinkingEffort??'high'}}]
    : client.thinking && !openAIChatToolsNeedNone ? thinkingVariants : [{ key: 'none', extra: openAIChatToolsNeedNone ? { reasoning_effort: 'none' } : {} }];
  // 已知不支持 tool_calls 的端点：不再带 tools，省一次必然失败的往返
  const toolsEnabled = !!tools?.length && client.supportsTools !== false;
  if (toolsEnabled) {
    baseBody.tools = tools;
    baseBody.tool_choice = 'auto';
  }
  if (client.temperature != null && !openAIReasoningModel) baseBody.temperature = client.temperature;
  if (client.promptCacheKey) baseBody.prompt_cache_key = client.promptCacheKey;

  // Ignoring stream:true must not cause a replay of a potentially billable request.
  outer: for (;;) {
    const body = { ...baseBody, stream: true, stream_options: { include_usage: true } };

    let res;
    // 思考参数逐档尝试：被 400/422 拒（未知参数等）就换下一档，最后一档仍失败
    // 才按普通错误上报。非 thinking 请求只有一档，行为与从前完全一致。
    for (const variant of thinkingVariantsForClient) {
      const reqBody = { ...body, ...variant.extra };
      let detail = '';
      try {
        res = await modelFetch(client.baseURL + '/chat/completions', {
          method: 'POST',
          signal,
          headers: {
            'content-type': 'application/json',
            ...(client.apiKey ? { authorization: `Bearer ${client.apiKey}` } : {}),
            ...(officialGoogle ? { 'x-goog-api-client': 'tora-desktop/1.0.0' } : {}),
            ...(client.provider==='tochat-official'?{'x-tora-feature':client.appMode==='tocode'?'tocode':'work','x-tochat-mode':client.tochatMode||'chat','x-tochat-message-id':client.tochatMessageId||randomUUID(),'x-tochat-request-id':randomUUID()}:{}),
            // 任务模式声明（ask|craft），网关按模式倍率差异化计费；非官方端点会忽略此头
            'x-tora-mode': client.mode || 'craft'
          },
          body: JSON.stringify(reqBody)
        });
      } catch (e) {
        if (signal?.aborted) throw Object.assign(new Error('已中止'), { code: 'ABORTED' });
        throw modelConnectionError('模型服务', client.baseURL, e);
      }

      if (res.ok) {
        // 这一档能用，缓存起来 —— 同一端点后续请求直接用对的那档
        if (client.thinking && !openAIChatToolsNeedNone) thinkingParamCache.set(thinkingKey, variant.key);
        break;
      }
      try { detail = (await res.text()).slice(0, 400); } catch { /* ignore */ }
      // 端点压根不支持 function calling → 记下能力，交给 agent 降级为文本 ReAct
      if (toolsEnabled && (res.status === 400 || res.status === 422 || res.status === 500)
        && /tool|function[_ ]?call/i.test(detail)) {
        const err = new Error(`模型 ${client.model} 不支持工具调用（HTTP ${res.status}）：${detail.slice(0, 200)}`);
        err.code = 'TOOL_UNSUPPORTED';
        throw err;
      }
      // 思考参数被拒：换下一档（'none' 是最后一档，走到它就不会再 continue 了）
      if (client.thinking && variant.key !== 'none' && (res.status === 400 || res.status === 422)) {
        const next = thinkingVariants[thinkingVariants.indexOf(variant) + 1];
        thinkingParamCache.set(thinkingKey, next?.key ?? 'none');
        continue;
      }
      const hint = {
        401: 'API Key 无效或未授权',
        403: '无权限访问该模型',
        404: '接口路径或模型不存在（检查 baseURL 是否以 /v1 结尾）',
        429: '请求过于频繁或额度不足'
      }[res.status];
      // 上游返回 JSON 时只展示其 message（如 OpenAI 兼容接口的 error.message），
      // 不倾倒原始响应体；解析不出才回退原文。业务 code 挂到 err 供前端区分引导。
      let shown = detail;
      let bizCode = '';
      try {
        const j = JSON.parse(detail);
        const msg = j?.message || j?.error?.message || (typeof j?.detail === 'string' ? j.detail : j?.detail?.message);
        bizCode = String(j?.code || j?.error?.code || '');
        if (msg) {
          shown = String(msg);
        }
      } catch { /* 非 JSON 响应体，保持原文 */ }
      const err = new Error(hint ? `模型服务错误 ${res.status}：${hint}（${shown}）` : shown);
      if (bizCode) err.code = bizCode;
      throw err;
    }

    const message = { role: 'assistant', content: '' };
    const toolCalls = new Map();
    let usage = null;
    for await (const { format, data: ev } of readModelResponse(res, signal)) {
      if (ev.error) throw new Error('模型服务返回了错误响应');
      const choice = ev.choices?.[0];
      if (['content_filter', 'length', 'error'].includes(choice?.finish_reason) || choice?.message?.refusal || choice?.delta?.refusal) {
        throw new Error('模型响应被过滤或未完整生成');
      }
      if (ev.usage) usage = normalizeUsage(ev.usage);
      if (format === 'json') {
        const msg = ev.choices?.[0]?.message ?? {};
        message.content = typeof msg.content === 'string' ? sanitizeLoneSurrogates(msg.content) : '';
        const reasoning = msg.reasoning_content ?? msg.reasoning;
        if (typeof reasoning === 'string') message.reasoning_content = reasoning;
        if (typeof reasoning === 'string' && reasoning) onThinking?.(reasoning);
        if (message.content) onDelta?.(message.content);
        if (Array.isArray(msg.tool_calls) && msg.tool_calls.length) {
          message.tool_calls = msg.tool_calls.map((tc, i) => ({
            id: tc.id ?? `call_${i}`, type: 'function',
            function: { name: tc.function?.name ?? '', arguments: sanitizeLoneSurrogates(tc.function?.arguments ?? '') }
          }));
        }
        break;
      }
      if (Array.isArray(ev.tora_response_items)) message.tora_response_items = ev.tora_response_items;
      const delta = ev.choices?.[0]?.delta;
      if (!delta) continue;
      const reasoning = delta.reasoning_content ?? delta.reasoning;
      if (typeof reasoning === 'string' && reasoning) {
        message.reasoning_content = (message.reasoning_content || '') + reasoning;
        onThinking?.(reasoning);
      }
      if (delta.content) { message.content += delta.content; onDelta?.(delta.content); }
      for (const tc of delta.tool_calls || []) {
        const i = tc.index ?? 0;
        if (!toolCalls.has(i)) toolCalls.set(i, { id: tc.id ?? '', type: 'function', function: { name: '', arguments: '' } });
        const current = toolCalls.get(i);
        if (tc.id) current.id = tc.id;
        if (tc.function?.name) current.function.name += tc.function.name;
        if (tc.function?.arguments) current.function.arguments += tc.function.arguments;
      }
    }
    if (toolCalls.size) message.tool_calls = [...toolCalls.entries()].sort((a, b) => a[0] - b[0]).map(([, value]) => value);
    if (!message.content && !message.tool_calls?.length) throw new Error('模型返回空响应（可能被内容过滤或模型异常）');
    return { message, usage };
  }
}
