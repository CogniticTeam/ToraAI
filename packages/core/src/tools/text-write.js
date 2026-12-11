import { execFile } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, fchmodSync, fsyncSync, lstatSync, mkdirSync, openSync,
  readFileSync, renameSync, rmSync, writeFileSync,
} from 'node:fs';
import { dirname, extname, join } from 'node:path';
import { realpathAllowMissing } from '../security.js';

const revision = text => text === null ? null : createHash('sha256').update(text).digest('hex');
const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

export function rememberText(versions, path, text) {
  if (versions) versions.set(path, revision(text));
}

function fileStat(path) {
  try { return lstatSync(path); }
  catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}

function sameFile(before, after) {
  if (!before || !after) return before === after;
  return after.isFile() && before.dev === after.dev && before.ino === after.ino &&
    before.size === after.size && before.mtimeMs === after.mtimeMs && before.ctimeMs === after.ctimeMs;
}

function fileChanged() {
  return Object.assign(new Error('文件已发生变化。请先用 Read 核对最新内容，再保留外部改动继续编辑。'), {
    code: 'FILE_CHANGED',
  });
}

export function checkTextSnapshot(path, before, observed = fileStat(path)) {
  if (!sameFile(before, observed)) throw fileChanged();
}

export function loadEditableText(path, versions, displayedRevision) {
  const stat = fileStat(path);
  if (stat && !stat.isFile()) throw new Error('只支持编辑普通文本文件');
  let text = null;
  if (stat) {
    try { text = decoder.decode(readFileSync(path)); }
    catch (error) {
      if (error.code === 'ERR_ENCODING_INVALID_ENCODED_DATA') throw Error('只支持编辑 UTF-8 文本文件');
      throw error;
    }
    if (text.includes('\u0000')) throw new Error('只支持编辑文本文件');
    checkTextSnapshot(path, stat);
  }
  if (versions?.has(path) || displayedRevision !== undefined) {
    const current = revision(text);
    if ((versions?.has(path) && versions.get(path) !== current) ||
        (displayedRevision !== undefined && displayedRevision !== current)) throw fileChanged();
  }
  return { text, stat };
}

/** A failure before rename leaves the original file alone. */
export function writeTextAtomically(path, text, before, versions) {
  const directory = dirname(path);
  if (realpathAllowMissing(path) !== path) throw fileChanged();
  mkdirSync(directory, { recursive: true });
  const temp = join(directory, `.tora-write-${randomUUID()}.tmp`);
  const fd = openSync(temp, 'wx', before ? 0o600 : 0o666);
  try {
    try {
      writeFileSync(fd, text);
      if (before) fchmodSync(fd, before.mode & 0o777);
      fsyncSync(fd);
    } finally { closeSync(fd); }
    if (realpathAllowMissing(path) !== path || !sameFile(before, fileStat(path))) throw fileChanged();
    renameSync(temp, path);
    rememberText(versions, path, text);
  } finally { rmSync(temp, { force: true }); }
}

export function textWriteFailure(error, prefix) {
  const text = `${prefix}: ${error.message}`;
  if (error.code !== 'FILE_CHANGED') return text;
  return { ok: false, text, meta: { failure: { kind: 'file-changed', retryable: false } } };
}

const MAX_CHECK_BYTES = 512 * 1024;

/** Parse the exact snapshot that was saved, without resolving imports or running it. */
export async function savedSyntaxDiagnostic(path, before, text, ctx) {
  if (!ctx.desktopHarness || before === text || ctx.signal?.aborted || text.length > MAX_CHECK_BYTES) return '';
  const ext = extname(path);
  if ((ext !== '.mjs' && ext !== '.cjs') || Buffer.byteLength(text) > MAX_CHECK_BYTES) return '';
  const mode = ext === '.mjs' ? 'module' : 'commonjs';
  // A packaged desktop has Electron as execPath. Start its Node runtime with
  // a minimal environment so NODE_OPTIONS, loader hooks and preloads cannot run.
  const env = process.versions.electron ? { ELECTRON_RUN_AS_NODE: '1' } : {};
  if (process.platform === 'win32' && process.env.SystemRoot) env.SystemRoot = process.env.SystemRoot;
  try {
    return await new Promise(resolve => {
      const child = execFile(process.execPath, ['--check', '--input-type=' + mode, '-'], {
        env, signal: ctx.signal ?? undefined, timeout: 2500, killSignal: 'SIGKILL',
        windowsHide: true, maxBuffer: 2 * MAX_CHECK_BYTES + 16384,
      }, (error, _stdout, stderr) => {
        if (error?.code !== 1) return resolve('');
        const line = /^\[stdin\]:(\d+)\s*$/m.exec(stderr)?.[1];
        const reason = /\n(SyntaxError: [^\r\n]+)\r?\n\s+at /.exec(stderr)?.[1];
        resolve(line && reason ? `\nNode 语法检查：${path}:${line} — ${reason.slice(0, 240)}` : '');
      });
      child.stdin.on('error', () => {}); // Cancellation or a failed launch may close stdin early.
      child.stdin.end(text);
    });
  } catch { return ''; } // The completed write remains successful if the checker is unavailable.
}
