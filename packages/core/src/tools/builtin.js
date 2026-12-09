// 内置工具实现（低 token 设计：范围读、限行数、截断输出）
//
// 命名：工具名统一 **PascalCase**（Bash / Read / Write / Edit / Glob / Grep…），
// 与 agentscope SDK 内建工具族和前端 tool-renderers 的映射表一致 —— 否则
// 7 个专用渲染器（含 DiffPreview）和每轮改动统计全部失效。旧会话里的
// snake_case 名字通过 canonicalToolName() 归一化，历史消息仍可正常渲染。
//
// 安全：所有文件路径都经 resolveInRoots() 限制在工作目录（及显式放行的根）内；
// bash 子进程不再继承完整 process.env（见 security.js）。
import { readFileSync, statSync, readdirSync } from 'node:fs';
import { relative, sep } from 'node:path';
import { redact, resolveInRoots, cachedRoots } from '../security.js';
import { loadEditableText, rememberText, savedSyntaxDiagnostic, textWriteFailure, writeTextAtomically } from './text-write.js';
import { readTextPage, rememberDisplayedPage } from './text-read.js';
import { acquireShell, installShellExitHook, runOnce, releaseShell } from './shell.js';
import { sandboxOptionsForContext } from './shell-sandbox.js';
import { gitIsWrite } from './git.js';
import { gitTools } from './git.js';
import { repoMapTools } from './repomap.js';
import { checkpointTools } from './checkpoint.js';
import { webTools } from './web.js';
import { browserTools, browserIsWrite } from './browser.js';
import { computerTools, computerIsWrite } from './computer.js';
import { taskTools } from './tasks.js';
import { memoryTools } from './memory.js';
import { lspTools } from './lsp.js';
import { semanticTools } from './semantic.js';
import {webPreviewTool} from './web-preview.js';

installShellExitHook();

// ---------------------------------------------------------------- 工具名归一

/** 旧名（snake_case）→ 规范名（PascalCase）。也接受全小写写法。 */
const ALIASES = {
  bash: 'Bash', shell: 'Bash', run: 'Bash',
  read: 'Read', readfile: 'Read', read_file: 'Read', cat: 'Read',
  write: 'Write', writefile: 'Write', write_file: 'Write',
  edit: 'Edit', editlines: 'Edit', editfile: 'Edit', edit_file: 'Edit', replace: 'Edit',
  glob: 'Glob', ls: 'Glob', list: 'Glob',
  grep: 'Grep', rg: 'Grep',
  // 注意：search 曾映射到 Grep（当时还没有语义检索工具）。现在有了真正的
  // Search（倒排索引按词匹配），search 归它更符合直觉，Grep 只留 grep/rg。
  search: 'Search', semantic_search: 'Search', code_search: 'Search',
  webfetch: 'WebFetch', web_fetch: 'WebFetch', fetch: 'WebFetch',
  websearch: 'WebSearch', web_search: 'WebSearch',
  git: 'Git', repomap: 'RepoMap', repo_map: 'RepoMap', repomap_tool: 'RepoMap',
  checkpoint: 'Checkpoint',
  lsp: 'Lsp', symbol: 'Lsp', symbols: 'Lsp', definition: 'Lsp', goto_definition: 'Lsp',
  find_references: 'Lsp', references: 'Lsp', diagnostics: 'Lsp', hover: 'Lsp',
  browser: 'Browser', browse: 'Browser', web_browser: 'Browser', webbrowser: 'Browser',
  webpreview: 'WebPreview', web_preview: 'WebPreview',
  computer: 'Computer', desktop: 'Computer', screen: 'Computer', mouse: 'Computer', keyboard: 'Computer',
  toolsearch: 'ToolSearch', tool_search: 'ToolSearch', tooloutput: 'ToolOutput', tool_output: 'ToolOutput'
};

export function canonicalToolName(name) {
  const raw = String(name ?? '').trim();
  if (!raw) return raw;
  if (ALIASES[raw]) return ALIASES[raw];
  return ALIASES[raw.toLowerCase()] || raw;
}

// ---------------------------------------------------------------- 工具分类

/** read / write / execute 三类的语义分类（权限决策用） */
export function toolCategory(name, args = {}) {
  switch (canonicalToolName(name)) {
    case 'Read': case 'Glob': case 'Grep': case 'WebFetch': case 'WebSearch': case 'RepoMap':
    case 'Lsp': case 'Search': case 'WebPreview':
    case 'ToolSearch': case 'ToolOutput':
      return 'read';
    case 'Write': case 'Edit':
      return 'write';
    case 'Git':
      // git 子命令决定读还是写：status/diff/log 是读，commit/checkout 是写
      return gitIsWrite(String(args.subcommand ?? ''), args.args) ? 'write' : 'read';
    case 'Browser':
      // 导航算读、点击/输入算写（见 browserIsWrite 的说明）
      return browserIsWrite(String(args.action ?? '')) ? 'write' : 'read';
    case 'Computer':
      // 看屏幕算读；点/输/拖/滚/按键/动窗口都算写（见 computerIsWrite）
      return computerIsWrite(String(args.action ?? '')) ? 'write' : 'read';
    case 'Checkpoint':
      return args.action === 'restore' ? 'write' : 'read';
    case 'TaskCreate': case 'TaskUpdate':
      // 任务是会话状态里的持久写入（计划面板可见）
      return 'write';
    case 'TaskGet': case 'TaskList':
      return 'read';
    case 'MemorySave': case 'MemorySearch': case 'MemoryList': case 'MemoryForget':
      // 记忆工具只读写 ~/.tora/asapi/memories.json（用户记忆数据），不触碰
      // 工作区文件，归 write 会让默认权限模式每次弹确认卡，功能形同虚设；
      // 全归 read 放行。Forget 虽是删除，但删的是记忆不是文件，且指引限定
      // 只在用户明确要求时使用。
      return 'read';
    case 'AskUserQuestion':
      // 提问本身就是与用户交互，不该再被权限系统弹一张"确认卡"
      return 'read';
    // Team 工具族（队长权限层，默认 explore 模式下多数需要确认）
    case 'TeamCreate': case 'TeamDelete':
      return 'execute';
    case 'AgentCreate':
      return 'execute';
    case 'AgentRun': case 'AgentHandoff':
      return 'execute';
    case 'AgentMessage': case 'AgentList':
      return 'read';
    case 'TeamDocWrite':
      return 'write';
    case 'TeamDocRead':
      return 'read';
    case 'Bash':
      return 'execute';
    default:
      return 'execute';
  }
}

// ---------------------------------------------------------------- 通用

function truncate(s, limit) {
  if (s.length <= limit) return s;
  const head = Math.floor(limit * 0.7);
  const tail = Math.floor(limit * 0.25);
  return `${s.slice(0, head)}\n…[输出过长，已截断 ${s.length - head - tail} 字符]…\n${s.slice(-tail)}`;
}

/** 统一路径解析：越界返回错误文本，调用方直接 return */
function safePath(p, ctx) {
  const roots = ctx?.sandboxRoots?.length
    ? ctx.sandboxRoots
    : cachedRoots(ctx?.cwd);
  return resolveInRoots(p, roots);
}

/**
 * 相对工作目录的展示路径。
 * 用真实根（sandboxRoots[0]）而不是 ctx.cwd 做基准 —— 后者可能是未
 * 归一化的路径（/var vs /private/var），直接 relative 会吐出
 * "../../../../private/var/..." 这种谁也不想看到的东西。
 */
const rel = (ctx, abs) => {
  const root = ctx?.sandboxRoots?.[0] || cachedRoots(ctx?.cwd)[0] || ctx?.cwd;
  if (!root) return abs;
  const r = relative(root, abs);
  return r && !r.startsWith('..') ? r : abs;
};

// Offset of each physical line; a trailing LF does not create a diff line.
function lineOffsets(text) {
  const offsets = [0];
  for (let pos = text.indexOf('\n'); pos !== -1; pos = text.indexOf('\n', pos + 1)) offsets.push(pos + 1);
  return offsets;
}
function lineOf(offsets, pos) {
  let lo = 0, hi = offsets.length - 1;
  while (lo < hi) {
    const mid = Math.floor((lo + hi + 1) / 2);
    if (offsets[mid] <= pos) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

// Each region uses half-open line intervals in the original and the edited text.
function appendEditRegion(regions, aStart, aEnd, bStart, bEnd) {
  const previous = regions.at(-1);
  if (previous && aStart < previous.aEnd) {
    previous.aEnd = Math.max(previous.aEnd, aEnd);
    previous.bEnd = Math.max(previous.bEnd, bEnd);
  } else {
    regions.push({ aStart, aEnd, bStart, bEnd });
  }
}

function diffLines(text) {
  return String(text ?? '').match(/[^\n]*\n|[^\n]+$/g) ?? [];
}

// Generate both the model's bounded preview and the UI patch from the same rows.
function renderFileDiff(oldText, newText, path, regions, created, maxPreview = 24) {
  const a = diffLines(oldText);
  const b = diffLines(newText);
  const changes = [];
  for (const region of regions ?? [{ aStart: 0, aEnd: a.length, bStart: 0, bEnd: b.length }]) {
    let { aStart, bStart } = region;
    let aEnd = Math.min(region.aEnd, a.length);
    let bEnd = Math.min(region.bEnd, b.length);
    while (aStart < aEnd && bStart < bEnd && a[aStart] === b[bStart]) { aStart++; bStart++; }
    while (aStart < aEnd && bStart < bEnd && a[aEnd - 1] === b[bEnd - 1]) { aEnd--; bEnd--; }
    if (aStart < aEnd || bStart < bEnd) changes.push({ aStart, aEnd, bStart, bEnd });
  }

  const lines = [created ? '--- /dev/null' : `--- a/${path}`, `+++ b/${path}`];
  const preview = [];
  const counts = { '+': 0, '-': 0, ' ': 0 };
  function row(prefix, line) {
    const endsInLF = line.endsWith('\n');
    const body = endsInLF ? line.slice(0, -1) : line;
    lines.push(prefix + body);
    if (!endsInLF) lines.push('\\ No newline at end of file');
    if (++counts[prefix] <= (prefix === ' ' ? 3 : maxPreview)) preview.push(`${prefix} ${body}`);
  }

  // Merge touching context windows into one hunk and emit unchanged rows only once.
  const contextLines = 3;
  for (let first = 0; first < changes.length;) {
    let last = first;
    while (last + 1 < changes.length && changes[last + 1].aStart - changes[last].aEnd <= 2 * contextLines) last++;
    const start = changes[first];
    const end = changes[last];
    const pre = Math.min(start.aStart, contextLines);
    const post = Math.min(a.length - end.aEnd, contextLines);
    const aCount = end.aEnd - start.aStart + pre + post;
    const bCount = end.bEnd - start.bStart + pre + post;
    const aNo = start.aStart - pre + (aCount ? 1 : 0);
    const bNo = start.bStart - pre + (bCount ? 1 : 0);
    lines.push(`@@ -${aNo},${aCount} +${bNo},${bCount} @@`);
    let cursor = start.aStart - pre;
    for (let index = first; index <= last; index++) {
      const change = changes[index];
      for (let i = cursor; i < change.aStart; i++) row(' ', a[i]);
      for (let i = change.aStart; i < change.aEnd; i++) row('-', a[i]);
      for (let i = change.bStart; i < change.bEnd; i++) row('+', b[i]);
      cursor = change.aEnd;
    }
    for (let i = cursor; i < cursor + post; i++) row(' ', a[i]);
    first = last + 1;
  }
  const added = counts['+'], removed = counts['-'];
  if (added > maxPreview || removed > maxPreview) preview.push(`…（共新增 ${added} 行，删除 ${removed} 行）`);
  return { diff: lines.join('\n'), preview: preview.join('\n'), added, removed };
}

export function miniDiff(oldText, newText, maxLines = 24) {
  const { preview, added, removed } = renderFileDiff(oldText, newText, '', null, false, maxLines);
  return { diff: preview, added, removed };
}

// Public helper accepts the original inclusive region coordinates.
export function fileDiff(oldText, newText, path, regions, created = false) {
  const merged = [];
  for (const r of regions ?? []) appendEditRegion(merged, r.aStart, r.aEnd + 1, r.bStart, r.bEnd + 1);
  const { diff, added, removed } = renderFileDiff(oldText, newText, path, regions ? merged : null, created);
  return { diff, added, removed };
}

// ---------------------------------------------------------------- Bash

/** 让 shell 命令的输出只保留最后一次 $PWD（持久 shell 下 cd 会保留） */
export const bashTool = {
  name: 'Bash',
  description:
    '从工作区执行命令。用户给出的测试或构建命令可以直接运行。默认保留同次运行的 cd、export 和 source 状态。' +
    '长输出会截断。密钥类环境变量不会传进子进程。',
  parameters: {
    type: 'object',
    properties: {
      command: { type: 'string', description: '要执行的命令' },
      timeout: { type: 'number', description: '超时毫秒数，默认 120000' },
      reset: { type: 'boolean', description: 'true = 放弃当前 shell 会话重新开始（清掉 cd/export 的残留）' }
    },
    required: ['command']
  },
  async execute({ command, timeout = 120000, reset = false }, ctx) {
    if (!ctx?.cwd) return '工具不可用：未选择工作目录。';
    const limit = ctx.toolOutputLimit ?? 6000;
    if (reset) releaseShell(ctx.cwd, ctx.shellOwner);
    const sandbox = sandboxOptionsForContext(ctx);

    const persistent = ctx.persistentShell !== false;
    let res;
    if (persistent) {
      const sh = acquireShell(ctx.cwd, sandbox, ctx.shellOwner);
      if (sh) {
        res = await sh.run(command, timeout, ctx.signal);
        if (res.broken) {
          releaseShell(ctx.cwd, ctx.shellOwner);
          if (!res.dispatched && !ctx.signal?.aborted) {
            res = await runOnce(command, ctx.cwd, timeout, ctx.signal, sandbox);
          }
        }
      } else {
        res = await runOnce(command, ctx.cwd, timeout, ctx.signal, sandbox);
      }
    } else {
      res = await runOnce(command, ctx.cwd, timeout, ctx.signal, sandbox);
    }

    // cd 会改变后续所有工具的工作目录（这是持久 shell 的核心价值）
    if (res.cwd && ctx.onCwdChange) ctx.onCwdChange(res.cwd);

    const note = res.truncated ? '[输出超过捕获上限，仅保留开头和结尾]\n' : '';
    let out = `exit_code: ${res.exitCode}\n${note}${res.output ?? ''}`;
    if (res.aborted) out = `命令已被用户中止。\n` + out;
    if (res.timedOut) out = `命令超时（${timeout}ms）已终止。\n` + out;
    if (res.executionUnknown) out = '命令执行结果未知。请核对实际状态后再试。\n' + out;
    const safeOutput = redact(out);
    return ctx.archiveToolOutput ? safeOutput : truncate(safeOutput, limit);
  }
};

// ---------------------------------------------------------------- Read

const IMAGE_MIME = {
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
  '.gif': 'image/gif', '.webp': 'image/webp', '.bmp': 'image/bmp'
};

/** 从文件头读图片尺寸（零依赖，覆盖 PNG/JPEG/GIF/WebP/BMP） */
export function imageSize(buf, mime) {
  try {
    if (mime === 'image/png' && buf.length > 24) {
      return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) };
    }
    if (mime === 'image/gif' && buf.length > 10) {
      return { width: buf.readUInt16LE(6), height: buf.readUInt16LE(8) };
    }
    if (mime === 'image/bmp' && buf.length > 26) {
      return { width: buf.readInt32LE(18), height: Math.abs(buf.readInt32LE(22)) };
    }
    if (mime === 'image/jpeg') {
      let i = 2;
      while (i + 9 < buf.length) {
        if (buf[i] !== 0xFF) { i++; continue; }
        const marker = buf[i + 1];
        const len = buf.readUInt16BE(i + 2);
        if (marker >= 0xC0 && marker <= 0xCF && marker !== 0xC4 && marker !== 0xC8 && marker !== 0xCC) {
          return { height: buf.readUInt16BE(i + 5), width: buf.readUInt16BE(i + 7) };
        }
        i += 2 + len;
      }
    }
    if (mime === 'image/webp' && buf.length > 30 && buf.toString('ascii', 12, 16) === 'VP8X') {
      const w = 1 + (buf[24] | (buf[25] << 8) | (buf[26] << 16));
      const h = 1 + (buf[27] | (buf[28] << 8) | (buf[29] << 16));
      return { width: w, height: h };
    }
  } catch { /* 解析失败就算了 */ }
  return null;
}

function extOf(p) {
  const i = p.lastIndexOf('.');
  return i < 0 ? '' : p.slice(i).toLowerCase();
}

export const readTool = {
  name: 'Read',
  description:
    '读取文件。文本文件带行号返回；大文件用 offset/limit 只读需要的范围。' +
    '图片（png/jpg/gif/webp/bmp）会以视觉输入方式提供给支持视觉的模型，同时返回尺寸等元信息。',
  parameters: {
    type: 'object',
    properties: {
      path: { type: 'string', description: '文件路径（相对工作目录，或工作目录内的绝对路径）' },
      offset: { type: 'number', description: '起始行号（从 1 开始），默认 1' },
      limit: { type: 'number', description: '读取行数，默认 300，最多 2000' }
    },
    required: ['path']
  },
  async execute({ path, offset = 1, limit = 300 }, ctx) {
    const r = safePath(path, ctx);
    if (!r.ok) return r.reason;
    const abs = r.path;
    let st;
    try { st = statSync(abs); } catch (e) {
      if (e.code === 'ENOENT') rememberText(ctx.fileRevisions, abs, null);
      return `读取失败: ${e.message}`;
    }
    if (st.isDirectory()) {
      let entries;
      try { entries = readdirSync(abs); } catch (e) { return `读取失败: ${e.message}`; }
      const shown = entries.length > 300 ? '，显示前 300 项' : '';
      return `这是一个目录，共 ${entries.length} 项${shown}：\n${entries.slice(0, 300).join('\n')}`;
    }
    if (!st.isFile()) return '读取失败: 只支持普通文件或目录。';

    // ---- 图片：给模型真正的视觉输入 ----
    const mime = IMAGE_MIME[extOf(abs)];
    if (mime) {
      const buf = readFileSync(abs);
      const size = imageSize(buf, mime);
      const dim = size ? `${size.width}×${size.height}` : '尺寸未知';
      const meta = `图片 ${rel(ctx, abs)}（${mime.replace('image/', '').toUpperCase()}，${dim}，${(st.size / 1024).toFixed(1)}KB）`;
      // 只有确认模型支持视觉时才附带图像内容，否则会 400
      if (ctx.vision === true) {
        return { text: `${meta}\n（已作为图像输入附上，可直接查看内容）`, image: { media_type: mime, data_url: `data:${mime};base64,${buf.toString('base64')}` } };
      }
      return `${meta}\n当前模型通道未启用视觉输入，只能看到上述元信息。如需"看图"，请在设置里为支持视觉的模型打开 vision。`;
    }

    const start = Math.max(1, Math.trunc(offset));
    limit = Math.min(Math.max(1, Math.trunc(limit)), 2000);
    let page;
    try {
      page = await readTextPage(abs, st, start, limit, ctx);
    } catch (e) {
      if (ctx.signal?.aborted) throw e;
      if (e.code === 'FILE_CHANGED') return { ok: false, text: e.message, meta: { failure: { kind: 'file-changed', retryable: true } } };
      return `读取失败: ${e.message}`;
    }
    if (!page) {
      return `${rel(ctx, abs)} 是二进制文件（${(st.size / 1024).toFixed(1)}KB），无法按文本读取。`;
    }
    let raw = `${rel(ctx, abs)}（共 ${page.total} 行）`;
    if (start > page.total) {
      if (page.total) raw += `，第 ${start} 行超出范围。`;
    } else {
      if (start > 1 || page.end < page.total) raw += `，本次读取 ${start}-${page.end} 行`;
      raw += '\n' + page.body;
    }
    const displayed = redact(raw);
    const complete = !page.truncated && displayed === raw && (!ctx.archiveToolOutput || displayed.length <= (ctx.toolOutputLimit ?? 6000));
    const evidence = { path: abs, revision: page.revision, start, end: complete ? page.end : start - 1 };
    if (ctx.captureReadPage) ctx.captureReadPage(displayed, evidence);
    else rememberDisplayedPage(ctx, evidence);
    return displayed;
  }
};

// ---------------------------------------------------------------- Write

export const writeTool = {
  name: 'Write',
  description: '写入文件（整体覆盖）。新文件或全量重写时使用；局部修改请用 Edit。已读取的文件若有变化，先重新 Read。',
  parameters: {
    type: 'object',
    properties: {
      path: { type: 'string', description: '文件路径' },
      content: { type: 'string', description: '完整文件内容' }
    },
    required: ['path', 'content']
  },
  async execute({ path, content }, ctx) {
    const r = safePath(path, ctx);
    if (!r.ok) return r.reason;
    const abs = r.path;
    let before;
    try {
      const original = loadEditableText(abs, ctx.fileRevisions);
      before = original.text;
      writeTextAtomically(abs, content, original.stat, ctx.fileRevisions);
      ctx.fileReadRanges?.delete(abs);
    } catch (e) {
      return textWriteFailure(e, '写入失败');
    }
    const displayPath = rel(ctx, abs);
    const { diff, preview, added, removed } = renderFileDiff(before, content, displayPath, null, before == null);
    const head = before == null
      ? `已创建 ${displayPath}（${content.length} 字符，${added} 行）`
      : `已写入 ${displayPath}（+${added}/-${removed} 行，${content.length} 字符）`;
    const diagnostic = await savedSyntaxDiagnostic(displayPath, before, content, ctx);
    return { text: head + diagnostic + (before != null && preview ? '\n' + preview : ''), meta: { diff, added, removed } };
  }
};

// ---------------------------------------------------------------- Edit

function editLineNumber(content, position) {
  let line = 1;
  for (let next = content.indexOf('\n'); next !== -1 && next < position; next = content.indexOf('\n', next + 1)) line++;
  return line;
}

// Compare whole trimmed lines only to explain a miss. A suggestion never reaches
// the writer until the model explicitly resubmits it as an exact replacement.
function editMatchHint(content, oldText, path) {
  const fallback = `请 Read 核对 ${path} 的原文；确认准确的原文与缩进再编辑。`;
  // Keep exceptional diagnostics bounded for generated sources. File IO and
  // normal exact matching continue to work for larger files.
  if (content.length > 2 * 1024 * 1024 || oldText.length > 8192 || !oldText.trim()) return fallback;
  const source = content.split('\n');
  const wanted = oldText.replace(/\r?\n$/, '').split('\n').map(line => line.trim());
  const normalized = '\n' + source.map(line => line.trim()).join('\n') + '\n';
  const pattern = '\n' + wanted.join('\n') + '\n';
  const at = normalized.indexOf(pattern);
  if (at === -1 || normalized.indexOf(pattern, at + 1) !== -1) return fallback;
  const line = editLineNumber(normalized, at);
  const end = line + wanted.length - 1;
  let actual = source.slice(line - 1, end).join('\n');
  if (oldText.endsWith('\n') && end < source.length) actual += '\n';
  else actual = actual.replace(/\r$/, '');
  const location = path + ':' + line + (end === line ? '' : '-' + end);
  if (actual.length > 1600 || redact(actual) !== actual) return `忽略行首尾空白后仅 ${location} 匹配。请 Read 该范围并按实际缩进提交。`;
  return `忽略行首尾空白后仅 ${location} 匹配。请核对后按实际缩进重新提交 old_string = ${JSON.stringify(actual)}`;
}

const editPath = { type: 'string', description: '文件路径' };
const editReplacement = { type: 'string', description: '替换后的内容' };
const lineEditDefinition = {
  type: 'function', function: {
    name: 'EditLines',
    description: '按原文件行号替换本轮 Read 完整显示的闭区间。行号从 1 开始，区间与新内容行数无关。空串删除整行；非空替换保留原区间已有的末尾换行。',
    parameters: {
      type: 'object', properties: {
        path: editPath, start_line: { type: 'integer' }, end_line: { type: 'integer' }, new_string: editReplacement,
      }, required: ['path', 'start_line', 'end_line', 'new_string'],
    },
  },
};

export const editTool = {
  name: 'Edit',
  description: '对文件做精确字符串替换。old_string 必须与文件内容完全一致且唯一，除非 replace_all=true。',
  parameters: {
    type: 'object',
    properties: {
      path: editPath,
      old_string: { type: 'string', description: '要替换的原文（含精确空白）' },
      new_string: editReplacement,
      replace_all: { type: 'boolean', description: '替换所有匹配（默认 false，仅替换且要求唯一）' }
    },
    required: ['path', 'old_string', 'new_string']
  },
  lineDefinition: lineEditDefinition,
  // Accept line-shaped Edit invocations from older clients. The advertised
  // definitions stay disjoint so constrained decoders cannot mix both forms.
  invocationSchema(name, args) {
    return name.toLowerCase() === 'editlines' || args.start_line !== undefined || args.end_line !== undefined
      ? lineEditDefinition.function.parameters : this.parameters;
  },
  async execute({ path, old_string, new_string, replace_all, start_line, end_line }, ctx, { structuredErrors = false } = {}) {
    const r = safePath(path, ctx);
    if (!r.ok) return r.reason;
    const abs = r.path;
    const displayPath = rel(ctx, abs);
    const failure = (kind, text) => structuredErrors ? { ok: false, text, meta: { failure: { kind, retryable: false } } } : text;
    const rangeMode = start_line !== undefined || end_line !== undefined;
    if (typeof new_string !== 'string' || (!rangeMode && typeof old_string !== 'string')) {
      return failure('invalid-arguments', 'Edit 需要 path、old_string 和 new_string。');
    }
    const lastRead = rangeMode ? ctx.fileReadRanges?.get(abs) : null;
    let original;
    try {
      original = loadEditableText(abs, ctx.fileRevisions, lastRead?.revision);
    } catch (e) {
      return textWriteFailure(e, '读取失败');
    }
    const content = original.text;
    if (content === null) return '读取失败: 文件不存在。请核对路径，或使用 Write 创建。';

    async function commitEdit(next, regions, summary) {
      try {
        writeTextAtomically(abs, next, original.stat, ctx.fileRevisions);
        ctx.fileReadRanges?.delete(abs);
      } catch (e) {
        return textWriteFailure(e, '写入失败');
      }
      const { diff, preview, added, removed } = renderFileDiff(content, next, displayPath, regions);
      const head = `已修改 ${displayPath}（${summary}，+${added}/-${removed} 行）`;
      const diagnostic = await savedSyntaxDiagnostic(displayPath, content, next, ctx);
      return { text: head + diagnostic + (preview ? '\n' + preview : ''), meta: { diff, added, removed } };
    }

    if (rangeMode) {
      const offsets = lineOffsets(content);
      const total = offsets.length - (offsets.at(-1) === content.length ? 1 : 0);
      const location = `${displayPath}:${start_line}-${end_line}`;
      const bounds = total ? `原文件有效行号 1-${total}` : '原文件为空，没有可替换的行';
      if (old_string !== undefined || (replace_all !== undefined && replace_all !== false)) {
        return failure('invalid-arguments', `${location}：${bounds}。按原文 Edit 时只提交 path、old_string、new_string 和可选 replace_all，删去两个行号；按行编辑不能带 old_string 或 replace_all:true。`);
      }
      if (!Number.isSafeInteger(start_line) || !Number.isSafeInteger(end_line) || start_line < 1 || end_line < start_line || end_line > total) {
        return failure('invalid-arguments', `${location} 超出实际范围：${bounds}。start_line/end_line 指替换前的原文件行号，新内容可以有任意行数。`);
      }
      if (!lastRead?.ranges.some(([first, last]) => first <= start_line && end_line <= last)) {
        return failure('edit-unread-lines', `${location} 尚未完整显示。请 Read(path, offset=${start_line}, limit=${end_line - start_line + 1})，过长时分成较小的行范围。`);
      }
      const start = offsets[start_line - 1], end = offsets[end_line] ?? content.length;
      const selected = content.slice(start, end);
      const eol = selected.match(/\r?\n/)?.[0] ?? content.match(/\r?\n/)?.[0] ?? '\n';
      let replacement = new_string.replace(/\r?\n/g, eol);
      if (replacement && !replacement.endsWith('\n') && selected.endsWith('\n')) replacement += selected.endsWith('\r\n') ? '\r\n' : '\n';
      let next = content.slice(0, start) + replacement + content.slice(end);
      if (start === 0 && next && content.startsWith('\uFEFF') && !next.startsWith('\uFEFF')) next = '\uFEFF' + next;
      if (next === content) return failure('edit-no-change', `${location} 替换后内容相同，文件未修改。`);
      const rows = diffLines(replacement).length;
      // A deletion can move the UTF-8 BOM onto the next surviving line.
      const bomMoved = start === 0 && !replacement && next.startsWith('\uFEFF');
      const regions = [{ aStart: start_line - 1, aEnd: end_line + Number(bomMoved), bStart: start_line - 1, bEnd: start_line - 1 + rows + Number(bomMoved) }];
      return commitEdit(next, regions, `替换第 ${start_line}-${end_line} 行`);
    }
    if (old_string === '') return 'old_string 不能为空。';
    if (content.includes('\r\n') && !/(?<!\r)\n/.test(content)) {
      old_string = old_string.replace(/\r?\n/g, '\r\n');
      new_string = new_string.replace(/\r?\n/g, '\r\n');
    }
    const firstMatch = content.indexOf(old_string);
    if (old_string === new_string) {
      let location = displayPath;
      if (firstMatch >= 0) {
        const firstLine = editLineNumber(content, firstMatch);
        const lastLine = firstLine + editLineNumber(old_string, old_string.length - 1) - 1;
        location += ':' + firstLine + (lastLine === firstLine ? '' : '-' + lastLine);
      }
      return failure('edit-no-change', `${location}：old_string 与 new_string 相同，文件未修改。若仍需修复，请核对预期与当前行为，提交实际有变化的 new_string 后再验证。`);
    }
    if (firstMatch === -1) {
      return failure('edit-no-match', `${displayPath}：未找到匹配的 old_string，文件未修改。${editMatchHint(content, old_string, displayPath)}`);
    }
    if (!replace_all) {
      let matches = 1;
      for (let pos = content.indexOf(old_string, firstMatch + 1); pos !== -1; pos = content.indexOf(old_string, pos + 1)) matches++;
      if (matches > 1) return failure('edit-ambiguous', `old_string 出现 ${matches} 次。请提供更长上下文使其唯一，或设 replace_all=true。`);
    }
    const offsets = lineOffsets(content);
    const oldBreaks = old_string.split('\n').length - 1;
    const newBreaks = new_string.split('\n').length - 1;
    const regions = [];
    let count = 0;
    const next = content.replaceAll(old_string, (_match, pos) => {
      const oldLine = lineOf(offsets, pos);
      const newLine = oldLine + count * (newBreaks - oldBreaks);
      appendEditRegion(regions, oldLine, oldLine + oldBreaks + 1, newLine, newLine + newBreaks + 1);
      count++;
      return new_string;
    });
    return commitEdit(next, regions, `替换 ${count} 处`);
  }
};

// ---------------------------------------------------------------- Glob

function globToRegex(pattern) {
  let re = '';
  for (let i = 0; i < pattern.length; i++) {
    const c = pattern[i];
    if (c === '*') {
      if ((i === 0 || pattern[i - 1] === '/') && pattern.startsWith('**/', i)) {
        re += '(?:[^/]+/)*';
        i += 2;
      } else if (pattern[i + 1] === '*') { re += '[\\s\\S]*'; i++; }
      else re += '[^/]*';
    } else if (c === '?') re += '[^/]';
    else if ('\\^$.|+()[]{}'.includes(c)) re += '\\' + c;
    else re += c;
  }
  return new RegExp('^' + re + '$');
}

export const globTool = {
  name: 'Glob',
  description: '按通配符模式查找文件（如 src/**/*.js）。返回匹配路径列表（按修改时间排序）。',
  parameters: {
    type: 'object',
    properties: {
      pattern: { type: 'string', description: 'glob 模式' },
      path: { type: 'string', description: '搜索根目录，默认当前工作目录' }
    },
    required: ['pattern']
  },
  async execute({ pattern, path = '.' }, ctx) {
    const r = safePath(path, ctx);
    if (!r.ok) return r.reason;
    const root = r.path;
    const re = globToRegex(pattern.startsWith('/') ? pattern.slice(1) : pattern);
    const results = [];
    const walk = (dir, depth) => {
      if (depth > 12 || results.length > 500) return;
      let entries;
      try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return; }
      for (const e of entries) {
        if (e.name.startsWith('.') || e.name === 'node_modules' || e.name === '.git') continue;
        const full = `${dir}/${e.name}`;
        if (e.isDirectory()) walk(full, depth + 1);
        else if (re.test(relative(root, full).split(sep).join('/'))) {
          try {
            if (e.isSymbolicLink() && !safePath(full, ctx).ok) continue;
            const stat = statSync(full);
            if (stat.isFile()) results.push({ p: full, m: stat.mtimeMs });
          } catch { /* skip */ }
        }
      }
    };
    let rootIsFile = false;
    try { rootIsFile = statSync(root).isFile(); } catch { /* ignore */ }
    if (rootIsFile) {
      results.push({ p: root, m: statSync(root).mtimeMs });
    } else {
      walk(root, 0);
    }
    results.sort((a, b) => b.m - a.m);
    if (!results.length) return `无匹配: ${pattern}`;
    return results.slice(0, 200).map((x) => rel(ctx, x.p) || x.p).join('\n') +
      (results.length > 200 ? `\n…共 ${results.length} 个匹配，仅显示前 200` : '');
  }
};

// ---------------------------------------------------------------- Grep

function buildRegex(pattern, ignoreCase) {
  try { return new RegExp(pattern, ignoreCase ? 'i' : ''); }
  catch { return new RegExp(pattern.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), ignoreCase ? 'i' : ''); }
}

export const grepTool = {
  name: 'Grep',
  description: '在文件内容中搜索正则表达式，返回匹配行（带行号）。优先用它定位，再配合 Read 精读。',
  parameters: {
    type: 'object',
    properties: {
      pattern: { type: 'string', description: '正则表达式' },
      path: { type: 'string', description: '搜索的文件或目录，默认当前工作目录' },
      glob: { type: 'string', description: '仅搜索匹配此 glob 的文件，如 *.js' },
      ignore_case: { type: 'boolean', description: '忽略大小写，默认 false' }
    },
    required: ['pattern']
  },
  async execute({ pattern, path = '.', glob, ignore_case = false }, ctx) {
    const r = safePath(path, ctx);
    if (!r.ok) return r.reason;
    const root = r.path;
    const re = buildRegex(pattern, ignore_case);
    const gRe = glob ? globToRegex(glob) : null;
    const results = [];
    const MAX = 200;
    const matchesFile = (name, filePath) => !gRe || gRe.test(glob.includes('/') ? filePath : name);
    function scan(file, content) {
      if (content.includes('\u0000')) return;
      const displayPath = rel(ctx, file) || file;
      let start = 0;
      for (let number = 1; results.length < MAX; number++) {
        const end = content.indexOf('\n', start);
        const line = end < 0 ? content.slice(start) : content.slice(start, end);
        if (re.test(line)) results.push(`${displayPath}:${number}: ${line.trim().slice(0, 200)}`);
        if (end < 0) break;
        start = end + 1;
      }
    }
    const walk = (dir, depth) => {
      if (depth > 12 || results.length >= MAX) return;
      let entries;
      try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return; }
      for (const e of entries) {
        if (results.length >= MAX) return;
        if (e.name.startsWith('.') || e.name === 'node_modules' || e.name === '.git') continue;
        const full = `${dir}/${e.name}`;
        if (e.isDirectory()) walk(full, depth + 1);
        else {
          if (!matchesFile(e.name, relative(root, full).split(sep).join('/'))) continue;
          try {
            if (e.isSymbolicLink() && !safePath(full, ctx).ok) continue;
            const st = statSync(full);
            if (!st.isFile() || st.size > 2 * 1024 * 1024) continue;
            scan(full, readFileSync(full, 'utf8'));
          } catch { continue; }
        }
      }
    };
    try {
      if (statSync(root).isFile()) {
        scan(root, readFileSync(root, 'utf8'));
      } else walk(root, 0);
    } catch (e) {
      return `搜索失败: ${e.message}`;
    }
    if (!results.length) return `无匹配: ${pattern}`;
    return redact(results.join('\n') + (results.length >= MAX ? `\n…结果已达 ${MAX} 条上限` : ''));
  }
};

// ---------------------------------------------------------------- HITL 提问

/**
 * AskUserQuestion —— 让模型在运行中途向用户提选择题、拿回答案再继续。
 *
 * 执行经 ctx.askUser 通道：agent.js 把一条 emit(问题事件) → await resolver
 * 的闭包挂到 ctx 上（同 permissionAsk 的 HITL 范式）。没有该通道时（子代理 /
 * 无人值守）返回兜底提示，让模型自行判断而非干等。
 */
export const askUserTool = {
  name: 'AskUserQuestion',
  requiresWorkspace: false,
  description:
    '向用户提问并等待其选择后继续。用于需求不明确、需要在几个方案里替用户拍板、' +
    '或需要补充关键信息时。一次可问 1-4 题，每题给 2-4 个互斥选项（label 简短、' +
    'description 说明取舍）；multiSelect=true 允许多选。不要把"其他"做成选项——' +
    '前端自带自由输入。拿不准默认值时优先问，而不是擅自假设。',
  parameters: {
    type: 'object',
    properties: {
      questions: {
        type: 'array',
        minItems: 1,
        maxItems: 4,
        description: '要问用户的问题（1-4 题）',
        items: {
          type: 'object',
          properties: {
            question: { type: 'string', description: '完整问题，以问号结尾' },
            header: { type: 'string', description: '极短标签（≤12 字），显示为问题分类 chip' },
            options: {
              type: 'array',
              minItems: 2,
              maxItems: 4,
              description: '候选项（2-4 个，互斥，除非 multiSelect）',
              items: {
                type: 'object',
                properties: {
                  label: { type: 'string', description: '选项显示文字（1-5 词）' },
                  description: { type: 'string', description: '该选项意味着什么 / 取舍' }
                },
                required: ['label', 'description']
              }
            },
            multiSelect: { type: 'boolean', description: 'true = 允许多选' }
          },
          required: ['question', 'header', 'options']
        }
      }
    },
    required: ['questions']
  },
  async execute({ questions }, ctx) {
    const ask = ctx?.askUser;
    if (typeof ask !== 'function') {
      return '当前运行环境没有用户交互通道（例如子代理或无人值守模式），无法向用户提问。请基于已知信息自行判断，或在结果里说明需要用户补充什么。';
    }
    const res = await ask({ questions: Array.isArray(questions) ? questions : [] });
    if (!res || res.cancelled) {
      return '用户取消了这个提问（未作答）。请基于已有信息继续，不要再就同一问题追问。';
    }
    // 把结构化答案排成模型好读的文本（题号 + 问题 + 所选/输入 + 补充信息）
    const lines = [];
    const qs = Array.isArray(questions) ? questions : [];
    for (let i = 0; i < qs.length; i++) {
      const a = res.answers?.[i];
      if (!a) continue;
      const picked = Array.isArray(a.selected) && a.selected.length ? a.selected.join('、') : '';
      const other = typeof a.other === 'string' && a.other.trim() ? a.other.trim() : '';
      const val = [picked, other].filter(Boolean).join('；') || '（跳过）';
      lines.push(`${i + 1}. ${qs[i]?.question ?? ''}\n   回答：${val}`);
    }
    if (res.note) lines.push(`补充信息：${res.note}`);
    return lines.length ? `用户回答：\n${lines.join('\n')}` : '用户提交了回答，但没有给出任何选择。';
  }
};

// ---------------------------------------------------------------- 汇总

// 其余工具各自独立成文件，这里做统一出口（顺序 = 呈现给模型的顺序）
export const coreFileTools = [bashTool, readTool, writeTool, editTool, globTool, grepTool];
export const hitlTools = [askUserTool];
export const builtinTools = [
  ...coreFileTools,
  ...webTools,
  ...gitTools,
  ...repoMapTools,
  ...checkpointTools,
  ...lspTools,
  ...semanticTools,
  ...browserTools,
  webPreviewTool,
  ...computerTools,
  ...taskTools,
  ...memoryTools,
  ...hitlTools
];
