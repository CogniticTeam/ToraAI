import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { open } from 'node:fs/promises';
import { TOOL_OUTPUT_ENTRY_BYTES } from './output.js';
import { checkTextSnapshot } from './text-write.js';

const unstableRevision = Symbol('unstable file snapshot');

// The ledger lives on one tool context (one run). Only fully displayed pages
// grant line edits; adjacent pages of the same content version may be combined.
export function rememberDisplayedPage(ctx, { path, revision, start, end }) {
  if (ctx.fileRevisions && ctx.fileRevisions.get(path) !== revision) return;
  const ledger = ctx.fileReadRanges ??= new Map();
  const previous = ledger.get(path);
  const ranges = previous?.revision === revision ? previous.ranges : [];
  if (start <= end) {
    let index = 0;
    while (index < ranges.length && ranges[index][1] + 1 < start) index++;
    const first = index;
    while (index < ranges.length && ranges[index][0] <= end + 1) {
      start = Math.min(start, ranges[index][0]);
      end = Math.max(end, ranges[index++][1]);
    }
    ranges.splice(first, index - first, [start, end]);
  }
  ledger.set(path, { revision, ranges });
}

function checkReadSnapshot(path, before, versions, observed) {
  try { checkTextSnapshot(path, before, observed); }
  catch (error) {
    // Only a successful Read can clear the sentinel. Keep a revision recorded
    // by a newer parallel read if one is already available.
    if (versions && !versions.has(path)) versions.set(path, unstableRevision);
    throw error;
  }
}

// Keep the displayed head and tail even when a generated file contains a
// single enormous line. The revision still covers every byte read.
export async function readTextPage(path, before, start, limit, { fileRevisions, toolOutputLimit = 6000, archiveToolOutput, signal }) {
  const hash = createHash('sha256');
  const headLimit = Math.floor(toolOutputLimit * 0.7);
  const tailLimit = Math.floor(toolOutputLimit * 0.25);
  const captureLimit = archiveToolOutput ? Math.max(toolOutputLimit, TOOL_OUTPUT_ENTRY_BYTES) : toolOutputLimit;
  let head = '', tail = '', outputLength = 0;
  function append(text) {
    if (outputLength < captureLimit) head += text.slice(0, captureLimit - outputLength);
    if (tailLimit > 0) tail = text.length >= tailLimit ? text.slice(-tailLimit) : (tail + text).slice(-tailLimit);
    outputLength += text.length;
  }

  let line = 1, atLineStart = true;
  let file;
  try {
    file = await open(path, constants.O_RDONLY | (constants.O_NONBLOCK ?? 0) | (constants.O_NOFOLLOW ?? 0));
    checkReadSnapshot(path, before, fileRevisions, await file.stat());
    const stream = file.createReadStream({ encoding: 'utf8', signal: signal ?? undefined });
    for await (const chunk of stream) {
      if (chunk.includes('\u0000')) return null;
      hash.update(chunk);
      let pos = 0;
      while (pos < chunk.length) {
        const newline = chunk.indexOf('\n', pos);
        if (line >= start && line < start + limit) {
          if (atLineStart) append(`${line > start ? '\n' : ''}${line}\t`);
          append(chunk.slice(pos, newline === -1 ? chunk.length : newline));
        }
        if (newline === -1) { atLineStart = false; break; }
        pos = newline + 1;
        line++;
        atLineStart = true;
      }
    }
  } finally {
    await file?.close();
    if (!signal?.aborted) checkReadSnapshot(path, before, fileRevisions);
  }
  const revision = hash.digest('hex');
  fileRevisions?.set(path, revision);
  const total = atLineStart ? line - 1 : line;
  let body = head;
  if (outputLength > captureLimit) {
    const prefix = head.slice(0, headLimit).replace(/[\uD800-\uDBFF]$/, '');
    const suffix = tail.replace(/^[\uDC00-\uDFFF]/, '');
    body = `${prefix}\n…[输出过长，已截断 ${outputLength - prefix.length - suffix.length} 字符]…\n${suffix}`;
  }
  return { total, end: Math.min(total, start + limit - 1), body, revision, truncated: outputLength > captureLimit };
}
