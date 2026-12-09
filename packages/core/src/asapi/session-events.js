// Append-only recovery journal for ASAPI sessions. The existing JSON record remains
// a compatibility snapshot; newer journal entries win when rebuilding a session.
import { closeSync, existsSync, fstatSync, fsyncSync, ftruncateSync, mkdirSync, openSync, readFileSync, readSync, statSync, writeSync } from 'node:fs';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { TORA_DIR } from '../config.js';

const SESSIONS_DIR = join(TORA_DIR, 'asapi', 'sessions');
export const JOURNAL_VERSION = 2;
const liveBases = new WeakMap();
const snapshotRevisions = new WeakMap();
const knownEvents = new Set(['run-started', 'run-started-delta', 'internal-snapshot', 'internal-append',
  'reply-progress', 'reply-progress-delta', 'reply-finished', 'message-deleted']);

function journalError(code, message, path) {
  return Object.assign(new Error(message), { code, path });
}
const conflict = () => journalError('SESSION_JOURNAL_CONFLICT', '会话日志基线已变化；保留两版数据，请使用匹配版本恢复后再写入。');
function checkSnapshotVersion(record) {
  const version = record?.__journal_version;
  if (version != null && version !== 0 && version !== 1 && version !== JOURNAL_VERSION) {
    throw journalError('SESSION_JOURNAL_UNSUPPORTED', '会话由不兼容的版本创建，已保护原始文件');
  }
}

export function sessionEventPath(sessionId, version) {
  if (!/^[\w-]+$/.test(sessionId)) throw new Error('非法会话 ID');
  const old = join(SESSIONS_DIR, `${sessionId}.events.jsonl`);
  const current = join(SESSIONS_DIR, `${sessionId}.events.v2.jsonl`);
  if (version === 1) return old;
  if (version === JOURNAL_VERSION) return current;
  if (version !== undefined) throw journalError('SESSION_JOURNAL_UNSUPPORTED', '会话日志版本不受支持');
  return existsSync(current) || !existsSync(old) ? current : old;
}

function committedEnd(fd, size) {
  for (let end = size; end > 0;) {
    const start = Math.max(0, end - 8192);
    const chunk = Buffer.allocUnsafe(end - start);
    if (readSync(fd, chunk, 0, chunk.length, start) !== chunk.length) throw new Error('会话事件日志读取不完整');
    const newline = chunk.lastIndexOf(10);
    if (newline >= 0) return start + newline + 1;
    end = start;
  }
  return 0;
}

function committedSize(path) {
  if (!existsSync(path)) return 0;
  const fd = openSync(path, 'r');
  try { return committedEnd(fd, fstatSync(fd).size); }
  finally { closeSync(fd); }
}

function snapshotRevision(path) {
  const s = statSync(path, { bigint: true });
  return `${s.dev}:${s.ino}:${s.size}:${s.ctimeNs}:${s.mtimeNs}`;
}

export function readSessionSnapshot(path) {
  // Stat first: an atomic replacement during the read forces a fresh check
  // on the next write instead of trusting the version of a discarded inode.
  const revision = snapshotRevision(path);
  const record = JSON.parse(readFileSync(path, 'utf8'));
  snapshotRevisions.set(record, revision);
  return record;
}

export function assertWritableSession(sessionId, record) {
  sessionEventPath(sessionId, 2); // Validate the ID before constructing a snapshot path.
  if (record?.__journal_readonly) throw record.__journal_readonly;
  const path = join(SESSIONS_DIR, `${sessionId}.json`);
  checkSnapshotVersion(record);
  if (existsSync(path)) {
    const revision = snapshotRevision(path);
    if (!record || snapshotRevisions.get(record) !== revision) {
      const disk = JSON.parse(readFileSync(path, 'utf8'));
      checkSnapshotVersion(disk);
      if (record) snapshotRevisions.set(record, revision);
    }
  } else if (record && (snapshotRevisions.has(record) || liveBases.has(record))) {
    throw journalError('SESSION_JOURNAL_CONFLICT', '会话快照已删除，不能用旧状态重新创建');
  }
}

export function appendSessionEvent(sessionId, type, data, record) {
  // Normal bridge writes carry cursors validated by loadSessionRecord. Low-level
  // writers without a base must verify the existing logs before appending.
  let source = record;
  if (!source) {
    sessionEventPath(sessionId, 2);
    const snapshot = join(SESSIONS_DIR, `${sessionId}.json`);
    source = existsSync(snapshot) ? readSessionSnapshot(snapshot) : {};
  }
  assertWritableSession(sessionId, source);
  if (type === 'run-started' && data.internalAppend) type = 'run-started-delta';
  if (type === 'reply-progress' && data.blockOffset !== undefined) type = 'reply-progress-delta';
  if (!knownEvents.has(type)) throw journalError('SESSION_JOURNAL_UNSUPPORTED', '会话日志事件不受支持');
  const base = record ? { legacyOffset: record.__journal_offset || 0, v2Offset: record.__journal_v2_offset || 0 }
    : readSessionEvents(sessionId, source);
  if (committedSize(sessionEventPath(sessionId, 1)) !== base.legacyOffset) throw conflict();
  const path = sessionEventPath(sessionId, 2);
  mkdirSync(SESSIONS_DIR, { recursive: true, mode: 0o700 });
  const event = { version: JOURNAL_VERSION, legacyBase: base.legacyOffset, id: randomUUID(), at: new Date().toISOString(), type, data };
  const fd = openSync(path, 'a+', 0o600);
  let v2Offset;
  try {
    const size = fstatSync(fd).size;
    const end = committedEnd(fd, size);
    if (end !== base.v2Offset) throw conflict();
    if (end !== size) ftruncateSync(fd, end);
    const line = Buffer.from(`${JSON.stringify(event)}\n`);
    let written = 0;
    while (written < line.length) written += writeSync(fd, line, written, line.length - written);
    fsyncSync(fd);
    v2Offset = end + written;
  } finally { closeSync(fd); }
  if (record) liveBases.set(record, base.legacyOffset);
  return { ...event, v2Offset, nextOffset: base.legacyOffset + v2Offset };
}

function readJournal(path, version, afterOffset) {
  if (!existsSync(path)) return { events: [], ends: [], start: 0, nextOffset: 0 };
  const fd = openSync(path, 'r');
  let contents, start;
  try {
    const size = fstatSync(fd).size;
    start = afterOffset >= 0 && afterOffset <= size ? afterOffset : 0;
    contents = Buffer.allocUnsafe(size - start);
    let read = 0;
    while (read < contents.length) {
      const count = readSync(fd, contents, read, contents.length - read, start + read);
      if (!count) throw new Error('会话事件日志读取不完整');
      read += count;
    }
  } finally { closeSync(fd); }
  const committedBytes = contents.lastIndexOf(10) + 1;
  const committed = contents.subarray(0, committedBytes).toString('utf8');
  const events = [], ends = [];
  let offset = start;
  for (const line of committed.split('\n')) {
    offset += Buffer.byteLength(line) + 1;
    if (!line) continue;
    let event;
    try { event = JSON.parse(line); } catch { throw journalError('SESSION_JOURNAL_CORRUPT', '会话事件 JSON 损坏', path); }
    if (event?.version !== undefined && event.version !== version) {
      throw journalError('SESSION_JOURNAL_UNSUPPORTED', `不支持的会话日志版本 ${event.version}，已保护原始文件`, path);
    }
    if (event?.version !== version || typeof event.type !== 'string' || !event.data) {
      throw journalError('SESSION_JOURNAL_CORRUPT', '会话日志事件损坏', path);
    }
    if (!knownEvents.has(event.type)) throw journalError('SESSION_JOURNAL_UNSUPPORTED', `不支持的会话日志事件 ${event.type}，已保护原始文件`, path);
    events.push(event);
    ends.push(offset);
  }
  return { events, ends, start, nextOffset: start + committedBytes };
}

export function readSessionEvents(sessionId, cursor = 0) {
  // Keep numeric offsets valid for a normal v1 -> v2 append-only migration.
  // On disk, keep the cursors independent so a downgraded binary cannot
  // consume newer events simply by opening/saving the compatibility JSON.
  const record = typeof cursor === 'object' ? cursor : null;
  checkSnapshotVersion(record);
  const oldPath = sessionEventPath(sessionId, 1), newPath = sessionEventPath(sessionId, 2);
  const numeric = !record && Number.isSafeInteger(cursor) && cursor > 0;
  const oldOffset = record?.__journal_offset || (numeric && !existsSync(newPath) ? cursor : 0);
  const newOffset = record?.__journal_v2_offset || (numeric && !existsSync(oldPath) ? cursor : 0);
  const legacy = readJournal(oldPath, 1, oldOffset);
  const current = readJournal(newPath, 2, newOffset);
  if (record && ((current.events.length && current.events[0].legacyBase !== legacy.nextOffset) ||
      (liveBases.has(record) && liveBases.get(record) !== legacy.nextOffset))) throw conflict();
  const nextOffset = legacy.nextOffset + current.nextOffset;
  const after = !record && cursor > 0 && cursor <= nextOffset ? cursor : 0;
  const events = [];
  // A completed downgrade/upgrade can append further v1 events between two
  // v2 runs. Use their recorded byte anchors, never machine timestamps.
  let i = 0, j = 0;
  while (i < legacy.events.length || j < current.events.length) {
    const event = i < legacy.events.length && (j === current.events.length || legacy.ends[i] <= current.events[j].legacyBase)
      ? legacy.events[i++] : current.events[j++];
    if ((legacy.ends[i - 1] ?? legacy.start) + (current.ends[j - 1] ?? current.start) > after) events.push(event);
  }
  return { events, legacyOffset: legacy.nextOffset, v2Offset: current.nextOffset, nextOffset };
}

function upsertDisplay(record, message) {
  if (!message?.id) return;
  if (record.deleted_message_ids?.includes(message.id)) return;
  const index = record.display.findIndex((item) => item.id === message.id);
  if (index < 0) record.display.push(message);
  else record.display[index] = message;
}

export function projectSessionEvents(record, events) {
  record.display ??= [];
  record.internal ??= [];
  for (const event of events) {
    if (event.version !== undefined && event.version !== 1 && event.version !== JOURNAL_VERSION) {
      throw journalError('SESSION_JOURNAL_UNSUPPORTED', `不支持的会话日志版本 ${event.version}，已保护原始文件`);
    }
    const { type, data } = event;
    if (type === 'run-started' || type === 'run-started-delta') {
      if (Array.isArray(data.internal)) record.internal = data.internal.slice();
      else if (data.internalAppend) appendHistory(record, data.internalAppend);
      upsertDisplay(record, data.user);
      upsertDisplay(record, data.reply);
    } else if (type === 'internal-snapshot') {
      if (Array.isArray(data.internal)) record.internal = data.internal.slice();
    } else if (type === 'internal-append') {
      appendHistory(record, data);
    } else if (type === 'reply-progress' || type === 'reply-progress-delta' || type === 'reply-finished') {
      if (Array.isArray(data.internal)) record.internal = data.internal.slice();
      if (data.blockOffset === undefined) upsertDisplay(record, data.reply);
      else if (!record.deleted_message_ids?.includes(data.reply?.id)) {
        const previous = record.display.find(message => message.id === data.reply?.id);
        if (!Number.isSafeInteger(data.blockOffset) || data.blockOffset < 0 ||
            !Array.isArray(previous?.content) || data.blockOffset > previous.content.length || !Array.isArray(data.reply?.content)) {
          throw journalError('SESSION_JOURNAL_CONFLICT', '回复内容增量与快照不匹配');
        }
        upsertDisplay(record, { ...data.reply, content: previous.content.slice(0, data.blockOffset).concat(data.reply.content) });
      }
    } else if (type === 'message-deleted' && typeof data.message_id === 'string') {
      record.deleted_message_ids = [...new Set([...(record.deleted_message_ids || []), data.message_id])];
      record.display = record.display.filter(message => message.id !== data.message_id);
    } else {
      throw journalError('SESSION_JOURNAL_UNSUPPORTED', `不支持的会话日志事件 ${type}，已保护原始文件`);
    }
  }
  return record;
}

function appendHistory(record, { offset, messages }) {
  if (!Number.isSafeInteger(offset) || offset < 0 || offset > record.internal.length || !Array.isArray(messages)) {
    throw journalError('SESSION_JOURNAL_CONFLICT', '会话上下文增量与快照不匹配');
  }
  // Saving metadata or an approval card can snapshot a live message before
  // its append is committed. Replaying just the identical overlap is safe.
  const overlap = Math.min(record.internal.length - offset, messages.length);
  for (let i = 0; i < overlap; i++) {
    if (!isDeepStrictEqual(record.internal[offset + i], messages[i])) throw journalError('SESSION_JOURNAL_CONFLICT', '会话上下文增量与快照不匹配');
  }
  for (let i = overlap; i < messages.length; i++) record.internal.push(messages[i]);
}

export function markInterruptedReply(record) {
  const reply = record.display?.at(-1);
  if (reply?.role !== 'assistant' || reply.finished_at !== null) return null;
  reply.finished_at = new Date().toISOString();
  reply.finished_reason = 'interrupted';
  for (const block of reply.content || []) {
    if (block.type === 'tool_call' && block.state === 'asking') block.state = 'finished';
  }
  return reply;
}

const UNKNOWN_RESULT = '上次运行在工具结果落盘前中断，执行结果未知。请先检查现有状态，避免重复有副作用的操作。';

/** Recover complete provider call/result groups from journaled intents and results. */
export function recoverInterruptedToolCalls(messages) {
  const recovered = [];
  for (let index = 0; index < messages.length;) {
    const message = messages[index++];
    recovered.push(message);
    if (message.role !== 'assistant') continue;
    if (message.tool_calls?.length) {
      const results = new Map();
      while (messages[index]?.role === 'tool') {
        const result = messages[index++];
        results.set(result.tool_call_id, result);
      }
      for (const call of message.tool_calls) {
        recovered.push(results.get(call.id) ?? {
          role: 'tool', tool_call_id: call.id, tool_name: call.function?.name,
          tool_state: 'error', content: UNKNOWN_RESULT,
        });
      }
    } else if (message.react_tool_call && !messages[index]?.tool_result) {
      recovered.push({
        role: 'user', tool_result: true, tool_name: message.react_tool_call,
        tool_state: 'error', content: `工具 ${message.react_tool_call}：${UNKNOWN_RESULT}`,
      });
    }
  }
  return recovered;
}
