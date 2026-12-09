import { randomUUID } from 'node:crypto';
import { contextLengthError, unsupportedToolsError, modelConnectionError, modelFetch, readModelResponse } from './model-transport.js';
import { sanitizeLoneSurrogates } from './model.js';

const clean = value => sanitizeLoneSurrogates(String(value ?? ''));

function imagePart(value) {
  const url = typeof value === 'string' ? value : value?.url;
  const match = /^data:(image\/[a-z0-9.+-]+);base64,([a-z0-9+/=]+)$/i.exec(String(url || ''));
  if (!match) throw new Error('Gemini 原生接口目前支持 Base64 图片；远程图片请先下载后附加');
  return { inlineData: { mimeType: match[1], data: match[2] } };
}

function contentParts(content, allowImages) {
  if (!Array.isArray(content)) return [{ text: clean(content) }];
  const parts = [];
  for (const part of content) {
    if (part?.type === 'text') parts.push({ text: clean(part.text) });
    else if (part?.type === 'image_url') {
      if (allowImages) parts.push(imagePart(part.image_url));
      else parts.push({ text: '[图片附件已省略：当前模型不支持视觉输入]' });
    }
  }
  return parts.length ? parts : [{ text: '' }];
}

function toolText(content) {
  if (Array.isArray(content)) return content.filter(part => part?.type === 'text').map(part => clean(part.text)).join('\n');
  return clean(content);
}

export function geminiRequestBody(client, messages, tools) {
  const contents = [], system = [], calls = new Map();
  for (const message of messages) {
    if (message.role === 'system' || message.role === 'developer') {
      system.push(toolText(message.content));
      continue;
    }
    if (message.role === 'tool') {
      const call = calls.get(message.tool_call_id);
      const part = { functionResponse: {
        name: call?.name || 'tool',
        ...(call?.id ? { id: call.id } : {}),
        response: { result: toolText(message.content) }
      } };
      const previous = contents.at(-1);
      if (previous?.role === 'user' && previous.parts[0]?.functionResponse) previous.parts.push(part);
      else contents.push({ role: 'user', parts: [part] });
      continue;
    }
    if (message.role === 'assistant') {
      const parts = Array.isArray(message.gemini_content) ? message.gemini_content : contentParts(message.content, client.vision !== false);
      const nativeCalls = parts.flatMap(part => part.functionCall ? [part.functionCall] : []);
      calls.clear();
      for (const [index, call] of (message.tool_calls || []).entries()) {
        // Older sessions generated call_0 again each turn, even when Gemini supplied an ID.
        const original = nativeCalls[index];
        calls.set(call.id, original || { name: call.function?.name });
        if (!Array.isArray(message.gemini_content)) {
          let args = {};
          try { args = JSON.parse(call.function?.arguments || '{}'); } catch { /* 保留空参数 */ }
          parts.push({ functionCall: { name: call.function?.name, args } });
        }
      }
      if (parts.length) contents.push({ role: 'model', parts });
      continue;
    }
    if (message.role === 'user') contents.push({ role: 'user', parts: contentParts(message.content, client.vision !== false) });
  }
  const body = { contents };
  if (system.length) body.systemInstruction = { parts: [{ text: system.filter(Boolean).join('\n\n') }] };
  const declarations = client.supportsTools === false ? [] : (tools || []).map(tool => ({
    name: tool.function?.name,
    description: tool.function?.description || '',
    parameters: tool.function?.parameters || { type: 'object', properties: {} }
  })).filter(tool => tool.name);
  if (declarations.length) {
    body.tools = [{ functionDeclarations: declarations }];
    body.toolConfig = { functionCallingConfig: { mode: 'AUTO' } };
  }
  const generationConfig = {};
  if (client.temperature != null) generationConfig.temperature = Number(client.temperature);
  if (client.thinking === false && /^gemini-2\.5-/i.test(client.model)) generationConfig.thinkingConfig = { thinkingBudget: 0 };
  if (Object.keys(generationConfig).length) body.generationConfig = generationConfig;
  return body;
}

function nativeUsage(raw) {
  if (!raw) return null;
  return {
    prompt_tokens: Number(raw.promptTokenCount) || 0,
    completion_tokens: Number(raw.candidatesTokenCount) || 0,
    total_tokens: Number(raw.totalTokenCount) || 0,
    cached_tokens: Number(raw.cachedContentTokenCount) || 0
  };
}

export async function geminiCompletion(client, { messages, tools, signal, onDelta, onThinking }) {
  const endpoint = `${client.baseURL}/models/${encodeURIComponent(client.model)}:streamGenerateContent?alt=sse`;
  let response;
  try {
    response = await modelFetch(endpoint, {
      method: 'POST', signal,
      headers: {
        'content-type': 'application/json', accept: 'text/event-stream',
        'x-goog-api-key': client.apiKey, 'x-goog-api-client': 'tora/1.0'
      },
      body: JSON.stringify(geminiRequestBody(client, messages, tools))
    });
  } catch (error) {
    if (signal?.aborted) throw Object.assign(new Error('已中止'), { code: 'ABORTED' });
    throw modelConnectionError('Gemini', client.baseURL, error);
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
    throw new Error(`Gemini API 错误 ${response.status}${shown ? `：${shown}` : ''}`);
  }

  const message = { role: 'assistant', content: '' }, toolCalls = [], nativeParts = [];
  let usage = null, complete = false;
  const absorb = event => {
    if (event.error) throw new Error(event.error.message || 'Gemini 返回错误');
    if (event.promptFeedback?.blockReason) throw new Error(`Gemini 请求被拦截：${event.promptFeedback.blockReason}`);
    const candidate = event.candidates?.[0];
    const reason = candidate?.finishReason;
    if (reason === 'STOP') complete = true;
    else if (reason && reason !== 'FINISH_REASON_UNSPECIFIED') throw new Error(`Gemini 回复未完成：${reason}`);
    for (const part of candidate?.content?.parts || []) {
      nativeParts.push(part);
      if (typeof part.text === 'string' && part.text) {
        if (part.thought) {
          message.reasoning_content = (message.reasoning_content || '') + part.text;
          onThinking?.(part.text);
        } else {
          message.content += part.text;
          onDelta?.(part.text);
        }
      }
      if (part.functionCall) {
        toolCalls.push({
          id: part.functionCall.id || `call_${randomUUID()}`, type: 'function',
          function: { name: part.functionCall.name, arguments: clean(JSON.stringify(part.functionCall.args ?? {})) }
        });
      }
    }
    if (event.usageMetadata) usage = nativeUsage(event.usageMetadata);
  };
  for await (const { format, data } of readModelResponse(response, signal)) {
    absorb(data);
    // Gateways may return a whole JSON response with no finishReason. An SSE
    // connection closing after a text or tool delta does not establish success.
    if (format === 'json') complete = true;
  }
  if (!complete) throw new Error('Gemini 流式响应中断，回复未完成');
  message.content = clean(message.content);
  if (toolCalls.length) {
    message.tool_calls = toolCalls;
    message.gemini_content = nativeParts;
  }
  if (!message.content && !toolCalls.length) throw new Error('Gemini 返回空响应');
  return { message, usage };
}
