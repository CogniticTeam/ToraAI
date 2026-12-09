// Rebuild evidence for one explicit continuation. Display survives model-history
// compaction; the model journal also covers a process exit before a card was saved.
import { contentToText, isUserRequest } from '../context.js';
import { parseReactAction } from '../react.js';
import { redact } from '../security.js';
import { emptyNodeTestReason, fileOnlyNodeTestRun, isSourcePath, isTestCommand, verificationCommand } from '../tools/verification-feedback.js';

const statuses = new Set(['passed','failed','not-run','incomplete','file-only','no-tests']);

function argsOf(input) {
  try { return JSON.parse(input); } catch { return {}; }
}

function evidenceFor(name, args, ok, text, meta, cwd, id) {
  const saved = meta?.verification_event;
  if (['Edit', 'Write', 'EditLines'].includes(name)) {
    if (saved?.type === 'edit') return saved;
    const unknown = text.startsWith('上次运行在工具结果落盘前中断');
    const delta = meta?.added > 0 || meta?.removed > 0 || meta?.diff?.startsWith('--- /dev/null\n');
    const changed = delta || /^已(?:创建|修改) /.test(text) || /^已写入 [^\n]*（\+(?!0\/-0 行)\d+\/-\d+ 行/.test(text);
    if (!ok || !changed) return unknown ? {id,type:'uncertain-edit'} : null;
    // Older tool results don't carry the effective args after PreToolUse.
    // The generated diff header or success report names the actual saved path.
    const path = /^\+\+\+ (.+)$/m.exec(meta?.diff || '')?.[1] || /^已(?:创建|修改|写入) (.+)（/m.exec(text)?.[1];
    if (path && path !== '/dev/null') return {id,type:'edit', ...(isSourcePath(path) && {path:redact(path)})};
    return null;
  }
  if (name !== 'Bash') return null;
  if (saved?.type === 'check' && typeof saved.command === 'string' && statuses.has(saved.status)) return saved;
  const argv = verificationCommand(args?.command);
  if (!isTestCommand(argv)) return null;
  let status;
  if (/^(?:命令超时|命令已被用户中止|命令执行结果未知|exit_code: null\n|上次运行在工具结果落盘前中断)/.test(text)) status='incomplete';
  else if (/^exit_code: -?\d+\n/.test(text)) {
    const empty = ok ? emptyNodeTestReason(text) : argv.includes('pytest') && /^exit_code: 5\n/.test(text) && /\bno tests (?:ran|collected)\b/i.test(text);
    status = empty ? 'no-tests' : !ok ? 'failed' : fileOnlyNodeTestRun(text, argv, cwd) ? 'file-only' : 'passed';
  }
  return status ? {id,type:'check',command:redact(args.command),status} : null;
}

export function recoverVerification(session, previousReplyId, userId) {
  const user = session.display.findLastIndex(m => m.role === 'user');
  if (user < 0 || session.display[user].id !== userId || session.display.at(-1)?.id !== previousReplyId) return null;
  const replies = session.display.slice(user + 1);
  if (!replies.length || replies.some((m, index) => m.role !== 'assistant' || (index > 0 && m.metadata?.resumed_from !== replies[index-1].id))) return null;

  const byParent = new Map(replies.slice(1).map(reply => [reply.metadata.resumed_from, reply.id]));
  const journal = new Map(replies.map(reply => [reply.id, []]));
  const request = session.internal.findLastIndex(isUserRequest);
  if (request >= 0 && (!session.internal[request].harness_user_id || session.internal[request].harness_user_id === userId)) {
    let attempt = replies[0].id, calls = new Map(), react;
    for (const message of session.internal.slice(request + 1)) {
      if (message.harness_resume) { attempt = byParent.get(message.harness_resume); calls.clear(); react = null; }
      else if (message.role === 'assistant') {
        calls = new Map((message.tool_calls || []).map(call => [call.id, call.function]));
        react = message.react_tool_call ? parseReactAction(message.content) : null;
      } else if (message.role === 'tool' || message.tool_result) {
        const call = calls.get(message.tool_call_id);
        const name = message.tool_name || call?.name || react?.tool;
        const text = contentToText(message.content).replace(/^工具 [^\n]+ 的执行结果（(?:成功|失败)）：\n/, '');
        const observation = evidenceFor(name, call ? argsOf(call.arguments) : react?.args, message.tool_state === 'success', text,
          message.tool_metadata, session.config?.cwd, message.tool_call_id);
        if (observation && journal.has(attempt)) journal.get(attempt).push(observation);
      }
    }
  }
  const files = new Set();
  let testStatus = 'not-run', lastCheck = null;
  const apply = event => {
    if (event.type === 'edit' || event.type === 'uncertain-edit') {
      if (typeof event.path === 'string') files.add(event.path);
      testStatus = 'not-run';
    } else if (event.type === 'check') {
      lastCheck = { command:event.command, status:event.status };
      if (files.size) testStatus = event.status;
    }
  };
  for (const reply of replies) {
    const calls = new Map(), shown = new Set();
    for (const block of reply.content || []) {
      if (block.type === 'tool_call') calls.set(block.id, block);
      if (block.type !== 'tool_result') continue;
      const call = calls.get(block.id);
      const text = (block.output || []).filter(p => p.type === 'text').map(p => p.text).join('\n');
      const observation = evidenceFor(block.name, argsOf(call?.input), block.state === 'success', text, block.metadata, session.config?.cwd, block.id);
      if (observation) { apply(observation); shown.add(observation.id); }
    }
    // Tool intents/results are fsynced before their display events. Only the
    // suffix after the last displayed observation can be newer than the cards.
    const events = journal.get(reply.id);
    const lastShown = events.findLastIndex(e => e.id && shown.has(e.id));
    for (const event of events.slice(lastShown + 1)) {
      if (!shown.has(event.id) && (event.id || !shown.size)) apply(event);
    }
    const finalStatus = reply.metadata?.harness?.verification?.testStatus;
    if (files.size && statuses.has(finalStatus)) testStatus = finalStatus;
  }
  return files.size ? {files:[...files], lastCheck, testStatus} : null;
}
