import { listSessions, loadSession } from '../../core/src/session.js';

export function resolveSession(idOrPrefix) {
  const prefix = String(idOrPrefix || '').trim();
  if (!prefix) throw new Error('请提供会话 ID 或 ID 前缀');
  const matches = listSessions().filter((s) => s.id === prefix || s.id.startsWith(prefix));
  const exact = matches.find((s) => s.id === prefix);
  if (!exact && matches.length > 1) {
    throw new Error(`会话 ID 前缀「${prefix}」不唯一：${matches.slice(0, 5).map((s) => s.id).join(', ')}`);
  }
  const match = exact || matches[0];
  if (!match) throw new Error(`未找到会话「${prefix}」`);
  const session = loadSession(match.id);
  if (!session) throw new Error(`会话「${match.id}」无法读取`);
  return session;
}

function messageText(content) {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) {
    return content.filter((block) => block?.type === 'text').map((block) => block.text || '').join('\n');
  }
  return content == null ? '' : String(content);
}

export function formatSessionExport(session, format = 'md') {
  if (!['md', 'json'].includes(format)) throw new Error(`不支持的导出格式「${format}」，可选 md 或 json`);
  if (format === 'json') return JSON.stringify(session, null, 2);
  const lines = [
    `# ${session.title || '会话'}`,
    '',
    `- 会话 ID: \`${session.id}\``,
    `- 创建: ${session.created || ''}`,
    `- 更新: ${session.updated || ''}`,
    '',
    '---',
    ''
  ];
  for (const message of session.messages || []) {
    if (message.role === 'system') continue;
    const heading = message.role === 'user' ? '用户' : message.role === 'assistant' ? '助手' : '工具结果';
    lines.push(`## ${heading}`, '');
    const text = messageText(message.content);
    if (text) lines.push(message.role === 'tool' ? '```' : text);
    if (message.role === 'tool' && text) lines.push(text, '```');
    if (text || message.tool_calls?.length) lines.push('');
    for (const call of message.tool_calls || []) {
      lines.push('```tool_call', `${call.function?.name || call.name || '工具'} ${call.function?.arguments || ''}`, '```', '');
    }
  }
  return lines.join('\n');
}
