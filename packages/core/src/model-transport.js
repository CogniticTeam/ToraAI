// 桌面端注入 Electron 网络栈，以继承系统代理；CLI 默认使用 Node fetch。
// 不自动重试生成请求：连接中断时上游可能已经接收并计费。
let modelFetcher = null;

export function setModelFetcher(fetcher) {
  if (fetcher != null && typeof fetcher !== 'function') throw new TypeError('模型请求器必须是函数');
  modelFetcher = fetcher ?? null;
}

export function modelFetch(url, init) {
  return (modelFetcher ?? globalThis.fetch)(url, init);
}

export function contextLengthError(status, detail) {
  if (![400, 413, 422].includes(status)) return null;
  const pattern = /context_length_exceeded|context_window_exceeded|prompt (?:is )?too long|maximum context length|(?:exceeds?|exceeded) (?:the )?(?:model'?s? )?(?:(?:maximum|available) )?context (?:length|window|size)|context (?:length|window|size) (?:is )?(?:exceeded|too (?:large|long))/i;
  if (!pattern.test(detail)) return null;
  const error = Object.assign(new Error('请求超过模型的上下文长度上限'), { code: 'CONTEXT_LENGTH' });
  let message = detail;
  try { const body = JSON.parse(detail); message = body.error?.message ?? body.message; } catch { /* plain diagnostic */ }
  const sizes = /^request \((\d+) tokens\) exceeds the available context size \((\d+) tokens\)(?:,|$)/i.exec(String(message).trim());
  if (sizes) {
    const requestedTokens = Number(sizes[1]), contextWindow = Number(sizes[2]);
    if (Number.isSafeInteger(requestedTokens) && Number.isSafeInteger(contextWindow) && requestedTokens > contextWindow && contextWindow > 0) {
      Object.assign(error, { requestedTokens, contextWindow });
    }
  }
  return error;
}

// Cache capability failures only for a rejection of tool calling itself. Tool
// schemas, missing results and optional features such as parallel calls can
// fail on a model that fully supports ordinary tools.
const toolFeature = '(?:tools|functions|tool use|tool calls?|tool calling|function calling|function declarations?)';
const modelSubject = '(?:(?:(?:the|this|current|selected|requested) )*(?:model|endpoint|deployment|api|provider|server)(?: [\\w./:@-]+)?|[\\w.-]+[/:.-][\\w./:@-]+)';
const capabilityRefusals = [
  new RegExp(`^(?:${modelSubject} )?(?:does not|do not|doesnt|cannot) support (?:the )?${toolFeature}(?: parameter)?$`, 'i'),
  new RegExp(`^(?:the )?${toolFeature}(?: parameter)? (?:is |are )?(?:not supported|unsupported|not available|not enabled)(?: (?:by|for|on|in|with) (?:this |the |current |selected |requested )*(?:models?|endpoint|deployment|api)(?:[ :/][\\w./:-]+)?)?$`, 'i'),
  /^(?:unknown|unrecognized|unsupported|unexpected) (?:request )?(?:field|parameter|argument)(?: supplied)?(?:\s*:\s*|\s+)(?:tools|functions)(?:$| is not supported (?:by|with|for) this model$)/i,
  /^(?:(?:该|此|当前)?(?:模型|接口)|模型[\w./:-]+)?(?:不支持|未启用)(?:原生)?(?:工具调用|函数调用|function calling|tools)$/i,
];

export function unsupportedToolsError(status, raw) {
  if (![400, 404, 422].includes(status)) return null;
  let detail = raw;
  try { detail = JSON.parse(raw); } catch { /* plain provider diagnostic */ }
  const error = detail?.error || detail;
  const message = String(error?.message ?? (typeof error === 'string' ? error : '')).trim();
  const code = String(error?.code || '').toLowerCase();
  const rejectedParameter = ['unsupported_parameter', 'unknown_parameter'].includes(code) && ['tools', 'functions'].includes(error?.param);
  const capabilityCode = ['tools_not_supported', 'tool_calling_not_supported', 'function_calling_not_supported'].includes(code);
  const declaration = message.replace(/['"`‘’“”]/g, '').replace(/\b(tool|function)[_-](use|calls?|calling|declarations?)\b/gi, '$1 $2')
    .split(/[.;!]\s+|,\s*(?=please\b|try\b)|[。；]/i, 1)[0].replace(/[.!！]+$/, '').trim();
  if (!rejectedParameter && !capabilityCode && !capabilityRefusals.some(pattern => pattern.test(declaration))) return null;
  return Object.assign(new Error(`当前模型或接口不支持原生工具调用（HTTP ${status}）`), { code: 'TOOL_UNSUPPORTED' });
}

// Some gateways mislabel SSE as JSON or omit Content-Type; sniff only the prefix, never buffer a stream to EOF.
export async function* readModelResponse(response, signal) {
  const aborted = () => Object.assign(new Error('已中止'), { code: 'ABORTED' });
  const invalid = () => new Error('模型服务返回了无效的流式或 JSON 响应');
  if (signal?.aborted) throw aborted();
  if (!response.body) throw invalid();
  const reader = response.body.getReader(), decoder = new TextDecoder();
  const limit = 2 * 1024 * 1024, prefixes = ['data:', 'event:', ':', 'id:', 'retry:'];
  let format, buffer = '', pendingLine = '', data = [], size = 0, skipLF = false;
  const parse = text => { try { return JSON.parse(text); } catch { throw invalid(); } };
  const consume = line => {
    if (!line) {
      const payload = data.join('\n'); data = []; size = 0;
      return payload;
    }
    if (line === 'data' || line.startsWith('data:')) {
      const value = line.slice(5).replace(/^ /, '');
      size += value.length + 1;
      if (size > limit) throw invalid();
      data.push(value);
    }
    return '';
  };
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal?.addEventListener('abort', cancel, { once: true });
  try {
    while (true) {
      if (signal?.aborted) throw aborted();
      const { done, value } = await reader.read();
      if (signal?.aborted) throw aborted();
      buffer += done ? decoder.decode() : decoder.decode(value, { stream: true });
      if (!format) {
        const prefix = buffer.trimStart();
        if (prefix[0] === '{' || prefix[0] === '[') { format = 'json'; buffer = prefix; }
        else if (prefixes.some(field => prefix.startsWith(field))) { format = 'sse'; buffer = prefix; }
        else if (buffer.length > limit || (prefix && (done || !prefixes.some(field => field.startsWith(prefix))))) throw invalid();
      }
      if (format === 'sse') {
        if (skipLF && buffer) {
          if (buffer[0] === '\n') buffer = buffer.slice(1);
          skipLF = false;
        }
        let end;
        while ((end = buffer.search(/[\r\n]/)) >= 0) {
          const line = pendingLine + buffer.slice(0, end);
          pendingLine = '';
          skipLF = buffer[end] === '\r' && end === buffer.length - 1;
          const length = buffer[end] === '\r' && buffer[end + 1] === '\n' ? 2 : 1;
          buffer = buffer.slice(end + length);
          const payload = consume(line);
          if (!payload) continue;
          if (payload.trim() === '[DONE]') return;
          yield { format, data: parse(payload) };
        }
        // Search only the newly decoded fragment for delimiters on the next read.
        // A large single tool argument can span thousands of transport chunks.
        pendingLine += buffer;
        buffer = '';
        if (pendingLine.length > limit) throw invalid();
      }
      if (buffer.length > limit) throw invalid();
      if (done) break;
    }
    if (format === 'json') { yield { format, data: parse(buffer) }; return; }
    if (!format) throw invalid();
    if (pendingLine) consume(pendingLine);
    const payload = consume('');
    if (payload && payload.trim() !== '[DONE]') yield { format, data: parse(payload) };
  } catch (error) {
    if (signal?.aborted) throw aborted();
    throw error;
  } finally {
    signal?.removeEventListener('abort', cancel);
    await reader.cancel().catch(() => {});
    reader.releaseLock();
  }
}

export function modelConnectionError(service, baseURL, cause) {
  // 仅展示稳定错误代码，不回显可能包含凭证的底层错误正文。
  const code = cause?.cause?.code ?? cause?.code;
  const detail = typeof code === 'string' && /^[A-Z0-9_]+$/.test(code) ? `，${code}` : '';
  return new Error(`无法连接${service} ${baseURL}（网络请求失败${detail}）。请稍后重试或检查网络连接。`, { cause });
}
