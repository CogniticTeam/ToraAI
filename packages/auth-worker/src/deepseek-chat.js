export function nativeDeepSeek(model, route) {
  try { return ['deepseek-flash','deepseek-v4-pro'].includes(model) && route.protocol !== 'responses' && new URL(route.url).origin === 'https://api.deepseek.com'; }
  catch { return false; }
}

export function validateDeepSeekChat(body, route) {
  const native = nativeDeepSeek(body.model, route);
  const nativeTools = (body.tools || []).some(tool => ['deepseek_web_search', 'deepseek_read_url'].includes(tool?.type));
  const extensions = body.safety_check !== undefined || body.title !== undefined || nativeTools || body.messages.some(row => row.role === 'latest_reminder' || row.server_tool_calls !== undefined);
  if (extensions && !native) throw Error('此模型渠道不支持 DeepSeek 扩展功能');
  if (native && body.thinking !== undefined && !['enabled', 'disabled'].includes(body.thinking?.type)) throw Error('思考模式无效');
  if (body.safety_check !== undefined && body.safety_check?.level !== 'high') throw Error('内容安全审核参数无效');
  if (body.title !== undefined && typeof body.title?.enabled !== 'boolean') throw Error('标题参数无效');
  if (nativeTools && (body.tools.length > 2 || new Set(body.tools.map(x => x.type)).size !== body.tools.length || body.tools.some(tool => !['deepseek_web_search', 'deepseek_read_url'].includes(tool?.type) || Object.keys(tool).some(key => key !== 'type')))) throw Error('联网工具参数无效');
  for (let i = 0; i < body.messages.length; i++) {
    const row = body.messages[i];
    if (row.role === 'latest_reminder' && (!native || typeof row.content !== 'string' || row.content.length > 1000 || body.messages[i + 1]?.role !== 'user')) throw Error('用户元信息标记无效');
    if (row.server_tool_calls !== undefined && (row.role !== 'assistant' || !Array.isArray(row.server_tool_calls) || row.server_tool_calls.length > 256 || JSON.stringify(row.server_tool_calls).length > 2 * 1024 * 1024)) throw Error('联网上下文无效');
  }
  return { native, nativeTools };
}

export function deepSeekChatExtensions(body, route) {
  if (!nativeDeepSeek(body.model, route)) return {};
  return {
    ...(body.thinking ? { thinking: { type: body.thinking.type }, ...(body.thinking.type === 'disabled' ? { reasoning_effort: undefined } : {}) } : {}),
    ...(body.safety_check ? { safety_check: { level: 'high' } } : {}),
    ...(body.title ? { title: { enabled: body.title.enabled } } : {}),
  };
}
