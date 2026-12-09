import { contextLengthError, unsupportedToolsError, modelConnectionError, modelFetch, readModelResponse } from './model-transport.js';
import { normalizeUsage, sanitizeLoneSurrogates } from './model.js';

const clean = value => sanitizeLoneSurrogates(String(value ?? ''));
const reasoningModel = model => /^(?:o[1-9](?:[.-]|$)|gpt-[5-9](?:[.-]|$))/i.test(model);

function textContent(content) {
  if (Array.isArray(content)) return content.filter(part => part?.type === 'text').map(part => clean(part.text)).join('\n');
  return clean(content);
}

export function openAIResponsesBody(client, messages, tools) {
  const input = [], instructions = [];
  for (const message of messages) {
    if (message.role === 'system' || message.role === 'developer') {
      instructions.push(textContent(message.content));
      continue;
    }
    if (message.role === 'tool') {
      input.push({ type: 'function_call_output', call_id: message.tool_call_id, output: textContent(message.content) });
      continue;
    }
    if (message.role !== 'user' && message.role !== 'assistant') continue;
    const textType = message.role === 'assistant' ? 'output_text' : 'input_text';
    const parts = Array.isArray(message.content) ? message.content : [{ type: 'text', text: message.content }];
    const content = parts.flatMap(part => {
      if (part?.type === 'image_url' && message.role === 'user') {
        if (client.vision === false) return [{ type: 'input_text', text: '[图片附件已省略：当前模型不支持视觉输入]' }];
        return [{ type: 'input_image', image_url: part.image_url?.url }];
      }
      const text = clean(part?.text);
      return text ? [{ type: textType, text }] : [];
    });
    if (content.length) input.push({ role: message.role, content });
    for (const call of message.tool_calls || []) {
      input.push({ type: 'function_call', call_id: call.id, name: call.function?.name, arguments: clean(call.function?.arguments || '{}') });
    }
  }
  const body = {
    model: client.model,
    input,
    ...(tools?.length && client.supportsTools !== false ? {
      tools: tools.map(tool => ({
        type: 'function', name: tool.function.name,
        ...(tool.function.description ? { description: tool.function.description } : {}),
        parameters: tool.function.parameters || { type: 'object', properties: {} }, strict: false
      })),
      tool_choice: 'auto', parallel_tool_calls: true,
    } : {}),
    stream: true, store: false,
    ...(client.promptCacheKey ? { prompt_cache_key: client.promptCacheKey } : {})
  };
  if (instructions.length) body.instructions = instructions.filter(Boolean).join('\n\n');
  if (reasoningModel(client.model) && client.thinking) {
    body.reasoning = { effort: ['low', 'medium', 'high'].includes(client.thinkingEffort) ? client.thinkingEffort : 'high' };
  } else if (client.temperature != null && !reasoningModel(client.model)) body.temperature = client.temperature;
  return body;
}

function nativeUsage(raw) {
  if (!raw) return null;
  return normalizeUsage({
    prompt_tokens: raw.input_tokens,
    completion_tokens: raw.output_tokens,
    total_tokens: raw.total_tokens ?? (raw.input_tokens || 0) + (raw.output_tokens || 0),
    prompt_tokens_details: raw.input_tokens_details,
    completion_tokens_details: raw.output_tokens_details
  });
}

export async function openAIResponsesCompletion(client, { messages, tools, signal, onDelta, onThinking }) {
  let response;
  try {
    response = await modelFetch(client.baseURL + '/responses', {
      method: 'POST', signal,
      headers: {
        'content-type': 'application/json', accept: 'text/event-stream',
        ...(client.apiKey ? { authorization: `Bearer ${client.apiKey}` } : {})
      },
      body: JSON.stringify(openAIResponsesBody(client, messages, tools))
    });
  } catch (error) {
    if (signal?.aborted) throw Object.assign(new Error('已中止'), { code: 'ABORTED' });
    throw modelConnectionError('OpenAI Responses', client.baseURL, error);
  }
  if (!response.ok) {
    const detail = (await response.text().catch(() => '')).slice(0, 1000);
    const lengthError = contextLengthError(response.status, detail);
    if (lengthError) throw lengthError;
    let shown = detail.slice(0, 400);
    try {
      const body = JSON.parse(detail);
      shown = body.error?.message || body.message || shown;
    } catch { /* 非 JSON 错误正文 */ }
    const toolError = tools?.length && client.supportsTools !== false && unsupportedToolsError(response.status, detail);
    if (toolError) throw toolError;
    throw new Error(`OpenAI Responses 错误 ${response.status}${shown ? `：${shown}` : ''}`);
  }

  const message = { role: 'assistant', content: '' }, calls = new Set(), aliases = new Map(), indices = new Map();
  let usage = null, completed = false;
  const remember = (item, index) => {
    if (item.type !== 'function_call') return;
    const byItem = aliases.get(item.id), byCall = aliases.get(item.call_id);
    // An early chunk may identify the item only by fc_*, then the completion
    // supplies only call_*. The stable output index ties those snapshots together.
    const entry = byItem || byCall || indices.get(index) || { name: '', arguments: '' };
    if ((byItem && byCall && byItem !== byCall) ||
        (entry.itemId && item.id && entry.itemId !== item.id) ||
        (entry.callId && item.call_id && entry.callId !== item.call_id) ||
        (entry.name && item.name && entry.name !== item.name)) throw new Error('Responses 工具调用标识冲突，已停止执行');
    if (item.id) { entry.itemId = item.id; aliases.set(item.id, entry); }
    if (item.call_id) { entry.callId = item.call_id; aliases.set(item.call_id, entry); }
    if (index !== undefined) indices.set(index, entry);
    if (item.name) entry.name = item.name;
    if (typeof item.arguments === 'string' && item.arguments) entry.arguments = item.arguments;
    calls.add(entry);
  };
  const absorbText = (text, thinking = false) => {
    if (!text) return;
    if (thinking) {
      message.reasoning_content = (message.reasoning_content || '') + text;
      onThinking?.(text);
    } else {
      message.content += text;
      onDelta?.(text);
    }
  };
  const finish = result => {
    if (result?.status && result.status !== 'completed') throw new Error('OpenAI Responses 回复未完成');
    const output = result?.output || [];
    let text = null, reasoning = null;
    for (const [index, item] of output.entries()) {
      remember(item, index);
      if (item.type === 'message') {
        for (const part of item.content || []) {
          if (part.text != null || part.refusal != null) text = (text ?? '') + clean(part.text ?? part.refusal);
        }
      } else if (item.type === 'reasoning') {
        for (const part of item.summary || []) {
          if (part.text != null) reasoning = (reasoning ?? '') + clean(part.text);
        }
      }
    }
    // Compatible gateways may send just the first deltas and a complete final snapshot.
    const reconcile = (snapshot, field, notify) => {
      if (snapshot === null) return;
      const streamed = message[field] || '';
      if (notify && !snapshot.startsWith(streamed)) throw new Error('Responses 完成快照与已推送内容不一致，回复未完整接收');
      message[field] = snapshot;
      if (snapshot.length > streamed.length) notify?.(snapshot.slice(streamed.length));
    };
    reconcile(text, 'content', onDelta);
    reconcile(reasoning, 'reasoning_content', onThinking);
    usage = nativeUsage(result?.usage);
    completed = true;
  };
  const processEvent = event => {
    if (event.type === 'response.output_text.delta' || event.type === 'response.refusal.delta') absorbText(clean(event.delta));
    else if (event.type === 'response.reasoning_summary_text.delta') absorbText(clean(event.delta), true);
    else if (['response.output_item.added', 'response.output_item.done'].includes(event.type) && event.item) remember(event.item, event.output_index);
    else if (event.type === 'response.function_call_arguments.delta') {
      const call = aliases.get(event.item_id) || indices.get(event.output_index);
      if (!call || typeof event.delta !== 'string') throw new Error('Responses 工具调用格式无效');
      call.arguments += event.delta;
    } else if (event.type === 'response.function_call_arguments.done') {
      const call = aliases.get(event.item_id) || indices.get(event.output_index);
      if (call && typeof event.arguments === 'string' && event.arguments) call.arguments = event.arguments;
    } else if (event.type === 'response.completed') finish(event.response);
    else if (['response.failed', 'response.incomplete', 'error'].includes(event.type)) {
      throw new Error(event.error?.message || event.response?.error?.message || 'OpenAI Responses 回复失败或未完成');
    }
  };

  for await (const frame of readModelResponse(response, signal)) {
    if (frame.format === 'json') {
      if (!frame.data?.output) throw new Error('OpenAI Responses 返回了无效响应');
      finish(frame.data);
    } else processEvent(frame.data);
    if (completed) break;
  }
  if (!completed) throw new Error('OpenAI Responses 流式响应中断，回复未完成');
  if (calls.size) message.tool_calls = [...calls].map(call => {
    const id = call.callId || call.itemId;
    try {
      const args = JSON.parse(call.arguments || '{}');
      if (!id || !call.name || !args || typeof args !== 'object' || Array.isArray(args)) throw Error();
    } catch { throw new Error('Responses 工具调用参数不完整，已停止执行'); }
    return { id, type: 'function', function: { name: call.name, arguments: clean(call.arguments) } };
  });
  message.content = clean(message.content);
  if (!message.content && !message.tool_calls?.length) throw new Error('OpenAI Responses 返回空响应');
  return { message, usage };
}
