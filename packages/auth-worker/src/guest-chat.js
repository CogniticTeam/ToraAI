import { authError, readBoundedJSONBody } from './auth-security.js';
import { nativeDeepSeek } from './deepseek-chat.js';
import { channelApiKey, readOfficialCatalog, resolvedModels } from './official-model-catalog.js';

const modelID = 'deepseek-flash';
const unavailable = () => authError('guest_unavailable', '游客聊天暂时不可用，请稍后重试。', 503);

export async function handleGuestChat(request, env, {admit, maxOutput = 8192} = {}) {
  if (request.method !== 'POST') return authError('method_not_allowed', '请求方法无效', 405);
  let body;
  try {
    body = await readBoundedJSONBody(request, 32768);
  } catch (error) {
    return authError('invalid_guest_message', '请输入有效的文字消息。', error.message === 'body_too_large' ? 413 : 400);
  }
  const messages = body.messages;
  if (Object.keys(body).some(key => key !== 'messages') ||
      !Array.isArray(messages) || messages.length < 1 || messages.length > 35 ||
      messages.at(-1)?.role !== 'user' ||
      messages.some(row => !row || !['user', 'assistant'].includes(row.role) ||
        typeof row.content !== 'string' || !row.content.trim() ||
        Object.keys(row).some(key => key !== 'role' && key !== 'content'))) {
    return authError('invalid_guest_message', '请输入有效的文字消息。');
  }

  try {
    if (admit && !await admit()) return authError('guest_rate_limited', '访客请求过于频繁，请稍后重试。', 429);
    const model = resolvedModels(await readOfficialCatalog(env))[modelID];
    if (env.TOCHAT_ENABLED === '0' || !model?.enabled || !model.channel?.enabled || model.channel.deleted ||
        !nativeDeepSeek(modelID, model) || !model.modes.includes('chat')) return unavailable();
    const key = await channelApiKey(env, model.channel);
    if (!key) return unavailable();
    const upstream = await fetch(model.url, {
      method: 'POST',
      redirect: 'manual',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(180000)]),
      headers: {
        authorization: 'Bearer ' + key,
        'content-type': 'application/json',
        accept: 'text/event-stream',
      },
      body: JSON.stringify({
        model: model.upstreamModel,
        messages,
        stream: true,
        max_tokens: Math.min(model.maxOutput, maxOutput),
        thinking: { type: 'disabled' },
        safety_check: { level: 'high' },
      }),
    });
    if (upstream.status === 429) return authError('guest_busy', '模型服务繁忙，请稍后重试。', 429);
    if (!upstream.ok || !upstream.body ||
        !upstream.headers.get('content-type')?.toLowerCase().includes('text/event-stream')) return unavailable();
    return new Response(upstream.body, {
      headers: { 'content-type': 'text/event-stream; charset=utf-8', 'cache-control': 'no-store' },
    });
  } catch {
    return unavailable();
  }
}
