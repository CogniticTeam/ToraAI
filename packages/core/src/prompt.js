// 项目指令文件 + 系统提示词装配
//
// 问题：原来 SYSTEM_PROMPT 是 model.js 里写死的英文常量，所有项目共用一份 ——
// 模型进任何仓库都不知道该仓库的约定、构建命令、目录结构。
//
// 现在：每次运行都会去工作目录找约定文件（TORA.md / AGENTS.md / CLAUDE.md …），
// 连同 Git 状态与仓库骨架一起拼进系统提示词。系统提示词是稳定前缀，
// 对支持上下文缓存的厂商（DeepSeek / 智谱等）是缓存友好的位置。
import { closeSync, constants, existsSync, fstatSync, openSync, readSync } from 'node:fs';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { buildRepoMap, walkCodeFiles } from './tools/repomap.js';
import { readGitInfo } from './tools/git.js';
import { realpathOrSelf } from './security.js';

/** 同一目录中的约定文件优先级；不同层级从仓库根目录到 cwd 叠加。 */
export const INSTRUCTION_FILES = [
  'TORA.md',
  'COCODE.md', // 已有项目约定保持可读。
  'AGENTS.md',
  '.tora/AGENTS.md',
  '.cocode/AGENTS.md',
  'CLAUDE.md',
  '.cursorrules',
  '.github/copilot-instructions.md'
];

export const DEFAULT_INSTRUCTION_MAX_CHARS = 6000;

const cache = new Map();
const MAX_CACHED_INSTRUCTIONS = 128;

function instructionPrefix(path, limit) {
  const fd = openSync(path, constants.O_RDONLY | (constants.O_NONBLOCK ?? 0));
  try {
    const stat = fstatSync(fd, { bigint: true });
    if (!stat.isFile() || !stat.size) return null;
    const revision = `${stat.dev}:${stat.ino}:${stat.mtimeNs}:${stat.ctimeNs}:${stat.size}`;
    const cached = cache.get(path);
    if (cached?.revision === revision && cached.limit === limit) return cached.value;
    // Three UTF-8 bytes per UTF-16 code unit covers CJK as well as surrogate pairs.
    const size = Number(stat.size);
    const bytes = Buffer.allocUnsafe(Math.min(size, 3 * (limit + 1)));
    let offset = 0;
    while (offset < bytes.length) {
      const count = readSync(fd, bytes, offset, bytes.length - offset, null);
      if (!count) break;
      offset += count;
    }
    const prefix = bytes.toString('utf8', 0, offset);
    const text = prefix.slice(0, limit).replace(/[\uD800-\uDBFF]$/, '');
    const value = { text, truncated: offset < size || text.length < prefix.length };
    cache.delete(path);
    if (cache.size >= MAX_CACHED_INSTRUCTIONS) cache.delete(cache.keys().next().value);
    cache.set(path, { revision, limit, value });
    return value;
  } finally { closeSync(fd); }
}

function instructionDirectories(cwd) {
  const current = resolve(cwd);
  let root = current;
  for (let dir = current; ; dir = dirname(dir)) {
    if (existsSync(join(dir, '.git'))) { root = dir; break; }
    if (dirname(dir) === dir) break;
  }
  const dirs = [];
  for (let dir = current; ; dir = dirname(dir)) {
    dirs.push(dir);
    if (dir === root) break;
  }
  return dirs.reverse();
}

/**
 * 读取项目约定文件。
 * @returns {{file:string, text:string, truncated:boolean, sources:Array}|null}
 */
export function loadProjectInstructions(cwd, { maxChars = DEFAULT_INSTRUCTION_MAX_CHARS, maxTotalChars = 12000 } = {}) {
  if (!cwd) return null;
  const budget = Math.max(1, maxTotalChars);
  const sources = [];
  for (const dir of instructionDirectories(cwd)) {
    for (const name of INSTRUCTION_FILES) {
      const full = join(dir, name);
      if (!existsSync(full)) continue;
      let prefix;
      try { prefix = instructionPrefix(full, Math.max(0, Math.min(maxChars, budget))); }
      catch { continue; }
      if (!prefix) continue;
      sources.push({ file: relative(resolve(cwd), full) || name, ...prefix });
      break;
    }
  }
  if (!sources.length) return null;
  // 预算不足时优先保留更靠近当前目录的约定，最后仍按根到子目录排列。
  let remaining = budget;
  const kept = sources.slice().reverse().map((source) => {
    const text = source.text.slice(0, remaining).replace(/[\uD800-\uDBFF]$/, '');
    remaining -= text.length;
    return { ...source, text, truncated: source.truncated || text.length < source.text.length };
  }).reverse().filter((source) => source.text);
  return {
    file: kept.map((source) => source.file).join(' → '),
    text: kept.map((source) => `## ${source.file}${source.truncated ? '（已截断）' : ''}\n${source.text}`).join('\n\n'),
    truncated: kept.some((source) => source.truncated),
    sources: kept
  };
}

export { shouldInjectRepoMap } from './tools/repomap.js';

/**
 * 探测工作目录的上下文（约定文件 + git 状态 + repo map）。
 * 三者都 best-effort：任何一步失败都不影响主流程。
 */
export async function loadProjectContext(cwd, cfg = {}) {
  const out = { instructions: null, git: null, repoMap: '', changes: null };
  if (!cwd) return out;
  try {
    out.instructions = loadProjectInstructions(cwd, { maxChars: cfg.instructionMaxChars });
  } catch { /* ignore */ }
  try {
    out.git = await readGitInfo(cwd, { forPrompt: true });
  } catch { /* ignore */ }
  if (cfg.changesAware !== false) {
    try {
      out.changes = recentChanges(cwd, out.git, { limit: cfg.changesLimit ?? 12 });
    } catch { /* ignore */ }
  }
  if (cfg.repoMapInject !== false) {
    try {
      out.repoMap = buildRepoMap(cwd, {
        maxChars: cfg.repoMapMaxChars ?? 2500,
        minFiles: cfg.repoMapThreshold ?? 25,
      }).text;
    } catch { /* ignore */ }
  }
  return out;
}

/** 把项目上下文渲染成系统提示词的一段 */
export function renderProjectContext({ instructions, git, repoMap, changes }) {
  const parts = [];
  if (instructions) {
    parts.push(
      `# 项目约定（来源：${instructions.file}${instructions.truncated ? '；部分已截断' : ''}）\n` +
      `以下内容由仓库作者维护，优先级高于你的默认习惯，请严格遵守：\n\n${instructions.text.trim()}`
    );
  }
  if (git?.is_repo) {
    const bits = [`分支 ${git.branch ?? '(detached)'}`];
    if (git.dirty) bits.push(`${git.dirty} 个文件有改动`);
    if (git.ahead) bits.push(`领先远端 ${git.ahead}`);
    if (git.behind) bits.push(`落后远端 ${git.behind}`);
    parts.push(`# 仓库状态\n${bits.join('，')}。改动前先用 Git 看 diff，改完可以用 Git 提交或回滚。`);
  }
  if (changes?.length) {
    const remaining = (git?.dirty ?? git?.dirty_files?.length ?? 0) - changes.filter(c => c.dirty).length;
    const lines = changes.map((c) => `  ${c.dirty ? '*' : ' '} ${c.file}（${c.ago}）`);
    parts.push(
      `# 最近改动\n带 * 的是还没提交的（git 里的脏文件），其余按修改时间排序。\n` +
      `改动前先看这些文件的当前内容，不要假设它们还是你记忆里的样子。\n${lines.join('\n')}` +
      (remaining > 0 ? `\n（另有 ${remaining} 个脏文件未列出）` : '')
    );
  }
  if (repoMap) {
    parts.push(
      `# 仓库骨架（自动生成，只有签名没有函数体；需要细节用 Read / Grep，需要最新版可再调 RepoMap）\n${repoMap.trim()}`
    );
  }
  return parts.join('\n\n');
}

function humanAgo(ms) {
  const m = Math.floor(ms / 60000);
  if (m < 1) return '刚刚';
  if (m < 60) return `${m} 分钟前`;
  const h = Math.floor(m / 60);
  if (h < 24) return `${h} 小时前`;
  const d = Math.floor(h / 24);
  return d === 1 ? '昨天' : `${d} 天前`;
}

/**
 * 变更感知上下文：把「哪些文件刚被动过」摆到模型面前。
 * 为什么需要：模型对仓库的印象来自训练数据与本次对话，而磁盘上的文件可能
 * 已经变了（用户手改、上一个会话改的、git checkout 换过分支）。不告诉它，
 * 它就会信心十足地基于旧印象改代码。
 */
export function recentChanges(cwd, git, { limit = 12 } = {}) {
  if (!cwd) return null;
  const dirtySet = new Set(git?.dirty_files || []);
  const prefix = git?.root ? relative(git.root, realpathOrSelf(cwd)).split(sep).join('/') : '';
  const relativeBase = prefix ? prefix + '/' : '';
  const rows = [];
  const seen = new Set();
  for (const f of walkCodeFiles(cwd, { maxFiles: 3000 })) {
    const r = relative(cwd, f.path).split(sep).join('/');
    if (seen.has(r)) continue;
    seen.add(r);
    const gitPath = relativeBase + r;
    rows.push({ file: r, mtime: f.mtime, dirty: dirtySet.has(gitPath) });
  }
  // 脏文件一定进（它们是「正在写的东西」），其余按 mtime 排
  const dirty = rows.filter((r) => r.dirty).slice(0, limit);
  // Git reports a whole untracked subtree as "dir/". List that actual record:
  // ignored descendants must not individually acquire a dirty marker.
  for (const path of dirtySet) {
    if (dirty.length >= limit) break;
    if (!path.endsWith('/')) continue;
    const file = path.startsWith(relativeBase) ? path.slice(relativeBase.length) || './'
      : relativeBase.startsWith(path) ? './' : null;
    if (file) dirty.push({ file, dirty: true, ago: '含未跟踪文件' });
  }
  const rest = rows.filter((r) => !r.dirty).sort((a, b) => b.mtime - a.mtime).slice(0, Math.max(0, limit - dirty.length));
  const now = Date.now();
  const out = [...dirty, ...rest].map((r) => ({ file: r.file, dirty: r.dirty, ago: r.ago ?? humanAgo(Math.max(0, now - r.mtime)) }));
  return out.length ? out : null;
}

export function renderAgentRole(role = {}, { includeIdentity = true } = {}) {
  const name = role.name?.trim() || 'Covey';
  const parts = ['# Agent Role'];
  if (role.system_prompt?.trim()) parts.push(`Role instructions:\n${role.system_prompt.trim()}`);
  if (role.personality?.trim()) parts.push(`Personality:\n${role.personality.trim()}`);
  if (includeIdentity) parts.push(`Your name is ${JSON.stringify(name)}. Use this name when identifying yourself. Covey is both the name of this application and your name; Covey Chat and Covey Code are application modes, not your name. This is your current identity even if older messages used another name.`);
  parts.push('Role preferences do not change the available tools, permissions, or safety constraints.');
  return parts.join('\n\n');
}

/**
 * 装配本次运行的系统提示词：基础提示词 + 项目上下文（+ ReAct 模式说明）。
 * @param {object} opts
 * @param {string} opts.basePrompt  用户/内置的基础提示词
 * @param {object} opts.projectContext  loadProjectContext() 的结果
 * @param {boolean} [opts.reactMode]  模型不支持 tool_calls 时追加文本 ReAct 协议
 * @param {string[]} [opts.toolNames] ReAct 模式下把可用工具名列出来
 */
export function buildSystemPrompt({
  basePrompt, projectContext, reactMode = false, toolNames = [], hookContext = '', discoverTools = false, workspaceSelected = false,
}) {
  const parts = [String(basePrompt || '').trim()];
  if (discoverTools) parts.push(
    'Use ToolSearch to find specialized tools or enabled integrations when needed. For multi-step work, use the Task tools to record progress, and check unfinished tasks and the actual workspace when resuming. After making changes, verify the affected entry points. For web interfaces, use browser checks when available. Mark tasks complete only after verification, and report any checks that could not run.'
  );
  if (discoverTools && workspaceSelected) {
    parts.push('The workspace is already selected. Read, Edit, Glob and Grep resolve relative paths from its root, and Bash starts at that root. Use file tools to inspect known paths directly. Run an explicitly supplied command by itself from that directory. When using native tool calls, send independent file reads together.');
  }
  if (discoverTools || toolNames.includes('WebPreview')) parts.push(
    (discoverTools ? '网页交付时先用 ToolSearch 查找 WebPreview。' : '') +
    '创建或修改 HTML、官网、网页应用后，主动准备本地预览。独立 HTML 用 WebPreview 的 path 启动本地静态服务器；Vite、Next 等框架先按项目文档用 Bash 启动开发服务器（仅监听本机），确认页面就绪后用 WebPreview 的 url 登记。完成回复时保留预览服务器，Covey 会提供内置浏览器打开卡片。'
  );
  const ctxText = projectContext ? renderProjectContext(projectContext) : '';
  if (ctxText) parts.push(ctxText);
  if (hookContext) {
    parts.push(`# 来自用户钩子的上下文（UserPromptSubmit）\n${String(hookContext).trim()}`);
  }
  if (reactMode) {
    parts.push(toolNames.length
      ? `${REACT_PROTOCOL}\n   ${toolNames.join(', ')}\n6. ${discoverTools
        ? '也可使用 ToolSearch 返回的工具名与参数定义。ToolSearch 的参数是 query（名称或关键词）和可选的 scope（查找 MCP 或自定义工具时为 integrations）。'
        : 'args 里的参数名也必须严格照抄工具定义，写错会得到参数错误提示。'}`
      : REACT_PROTOCOL);
  }
  return parts.filter(Boolean).join('\n\n---\n\n');
}

/** 文本 ReAct 协议：给不支持 tool_calls 的模型用的降级说明 */
export const REACT_PROTOCOL = `# 工具调用协议（文本模式）
当前接入的模型不支持原生 function calling，请用**文本动作块**代替。规则：
1. 需要调用工具时，**只输出**一个 \`\`\`json 代码块，内容形如
   {"tool": "Read", "args": {"path": "src/a.js"}}
   动作块须独占整条回复。解释调用格式时，在示例代码块前加上正文。
2. 每次回复最多调用**一个**工具。
3. 收到工具结果后继续思考，直到可以给出最终答复。
4. 完成时输出 \`\`\`json 代码块 {"final": "给用户的最终答复"}，或直接输出正文，正文中可以包含代码示例。
5. 工具名必须是下列之一，参数名严格照抄：`;

// 兜底清单（正常情况下由 runAgent 传入真实工具名，见 buildSystemPrompt 的 toolNames）
export const AVAILABLE_TOOL_NAMES = [
  'Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep', 'WebFetch', 'WebSearch',
  'Git', 'RepoMap', 'Checkpoint', 'Lsp', 'Search'
];
