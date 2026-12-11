// 文本 ReAct 降级：给不支持 function calling 的模型用的动作解析
//
// 背景：agent.js 原来是 `if (!message.tool_calls?.length) return done()` ——
// 接入的模型一旦不支持 tool_calls，整个 Agent 直接失效，只会输出纯文本然后结束。
// 而项目卖点是「任何 OpenAI 兼容接口」，这条必须补。
//
// 协议：模型输出 ```json {"tool":"Read","args":{...}} ``` 表示要调工具，
// 输出 {"final": "..."} 或无 JSON 块表示最终答复。

/**
 * 从平衡括号的角度切出第一个完整 JSON 对象（考虑字符串与转义）。
 * 比 `/\{[\s\S]*\}/` 稳：不会把后面的散文吞进来。
 */
function sliceBalancedJson(text, startIdx) {
  let depth = 0;
  let inStr = false;
  let escaped = false;
  for (let i = startIdx; i < text.length; i++) {
    const c = text[i];
    if (inStr) {
      if (escaped) escaped = false;
      else if (c === '\\') escaped = true;
      else if (c === '"') inStr = false;
      continue;
    }
    if (c === '"') { inStr = true; continue; }
    if (c === '{') depth++;
    else if (c === '}') {
      depth--;
      if (depth === 0) return text.slice(startIdx, i + 1);
    }
  }
  return null;
}

function tryParse(raw) {
  if (!raw) return null;
  try {
    const v = JSON.parse(raw);
    return v && typeof v === 'object' ? v : null;
  } catch { return null; }
}

/**
 * 解析模型输出里的动作。
 * @returns {{tool:string, args:unknown}|{final:string}|null}
 *   null = 没有可识别的动作（调用方按"最终答复"处理）
 */
export function parseReactAction(content) {
  const text = String(content ?? '').trim();
  const fence = /^```(?:json)?\s*([\s\S]*?)```$/i.exec(text);
  const obj = tryParse(fence ? fence[1] : text);
  if (!obj || Array.isArray(obj)) return null;
  const keys = Object.keys(obj);
  if (keys.length === 1 && ['final', 'answer'].includes(keys[0]) && typeof obj[keys[0]] === 'string') {
    return { final: obj[keys[0]] };
  }
  const names = ['tool', 'action', 'tool_name', 'name'];
  const parameters = ['args', 'arguments', 'input', 'parameters'];
  const nameKey = names.find(key => Object.hasOwn(obj, key));
  const argsKey = parameters.find(key => Object.hasOwn(obj, key));
  if (!nameKey || (nameKey === 'name' && !argsKey) || keys.some(key => key !== nameKey && key !== argsKey)) return null;
  const tool = obj[nameKey];
  if (typeof tool !== 'string' || !tool.trim()) return null;
  const args = argsKey ? obj[argsKey] : {};
  // Keep malformed values for the common tool-argument validator. In particular,
  // an invalid argument string must never become a successful no-argument call.
  return { tool: tool.trim(), args: typeof args === 'string' ? tryParse(args) ?? args : args };
}

// Stream ordinary prose and source code immediately. A possible standalone
// JSON envelope must close before we know if it is a tool, a final, or just text.
export function createReactTextStream(emitText) {
  let mode = 'undecided';
  let prefix = '';
  return {
    push(text) {
      if (mode === 'plain') return emitText(text);
      if (mode === 'envelope') return;
      prefix += text;
      const start = prefix.trimStart().toLowerCase();
      if (!start || '```json'.startsWith(start)) return;
      mode = start.startsWith('{') || /^```(?:json\b|[\s{])/.test(start) ? 'envelope' : 'plain';
      if (mode === 'plain') emitText(prefix);
      prefix = '';
    },
    finish(content) {
      if (mode === 'plain') return null;
      const action = parseReactAction(content);
      if (!action?.tool) emitText(action?.final ?? content);
      return action;
    },
  };
}

/**
 * 极简平衡块解析（导出给测试用）
 */
export const __sliceBalancedJson = sliceBalancedJson;
