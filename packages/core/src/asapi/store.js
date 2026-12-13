// ASAPI 存储：agents / credentials / sessions（~/.tora/asapi/）
// sessions 双轨存储：internal（OpenAI 格式，供 runAgent/压缩治理）+ display（agentscope Msg[]，供前端）
import { readFileSync, writeFileSync, readdirSync, unlinkSync, mkdirSync, existsSync, statSync, renameSync, copyFileSync, rmSync } from 'node:fs';
import { basename, isAbsolute, join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';
import { gzipSync, gunzipSync } from 'node:zlib';
import { loadConfig, saveConfig, TORA_DIR } from '../config.js';
import { JOURNAL_VERSION, assertWritableSession, readSessionSnapshot, projectSessionEvents, readSessionEvents, sessionEventPath } from './session-events.js';
import { clearSessionToolOutputs, copySessionToolOutputs, deleteSessionToolOutputs } from './tool-outputs.js';
import { LEGACY_AGENT_NAME, PREVIOUS_AGENT_NAME } from '../legacy-migration.js';
// 规则里的工具名必须归一化到 PascalCase，否则 decidePermission 查表时
// 对不上（用户从 UI 存 "bash"，agent 里问的是 "Bash"）。builtin.js 不反向
// 依赖 asapi，不存在循环引用。
import { canonicalToolName } from '../tools/builtin.js';

export const ASAPI_DIR = join(TORA_DIR, 'asapi');
const AGENTS_PATH = join(ASAPI_DIR, 'agents.json');
const CREDS_PATH = join(ASAPI_DIR, 'credentials.json');
const SESSIONS_DIR = join(ASAPI_DIR, 'sessions');
const FORK_SNAPSHOTS_DIR = join(ASAPI_DIR, 'fork-snapshots');
const RECENTS_PATH = join(ASAPI_DIR, 'workspace-recents.json');
const SKILLS_PATH = join(ASAPI_DIR, 'skills.json');

// ---------- 最近工作目录（工作目录选择器「最近」列表） ----------
const RECENTS_MAX = 8;

/** 记录一次工作目录使用（去重置顶，最多保留 RECENTS_MAX 条）。 */
export function addWorkspaceRecent(dir) {
  if (!dir || typeof dir !== 'string') return;
  const list = listWorkspaceRecents();
  const next = [dir, ...list.filter((d) => d !== dir)].slice(0, RECENTS_MAX);
  writeJson(RECENTS_PATH, next);
}

/** 最近工作目录，最新在前。 */
export function listWorkspaceRecents() {
  const list = readJson(RECENTS_PATH, []);
  return Array.isArray(list) ? list.filter((d) => typeof d === 'string') : [];
}

const now = () => new Date().toISOString();
export const uid = () => randomUUID();

function readJson(path, fallback) {
  if (!existsSync(path)) return fallback;
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    // 损坏 ≠ 不存在：静默当"首次使用"重建会把用户数据直接覆盖丢失
    // （Agent 不存在事故）。隔离留证，人工还有恢复机会。
    try { renameSync(path, `${path}.corrupt-${Date.now()}`); } catch { /* 隔离失败时只能重建 */ }
    console.warn(`[store] ${basename(path)} 解析失败，已隔离为 *.corrupt-* 以便人工恢复`);
    return fallback;
  }
}
function writeJson(path, data) {
  mkdirSync(ASAPI_DIR, { recursive: true });
  // 原子写：先落临时文件再 rename，进程崩溃/强退不会把 JSON 截成半截
  const tmp = `${path}.tmp`;
  writeFileSync(tmp, JSON.stringify(data, null, 2));
  renameSync(tmp, path);
}

// ---------- Agents ----------
function defaultAgent() {
  return {
    id: uid(), created_at: now(), updated_at: now(), user_id: 'local',
    editable: false, builtin: 'covey', role_version: 2,
    data: {
      name: 'Covey', avatar: null, personality: '', chat_model_config: null, system_prompt: '',
      context_config: { trigger_ratio: 0.8, reserve_ratio: 0.2, tool_result_limit: 6000 },
      react_config: { max_iters: 40, stop_on_reject: true },
      review_config: { enabled: false, max_rounds: 1, min_tool_calls: 1, only_after_mutation: true },
      invite_config: { invitable: false, invite_description: null },
    },
  };
}

export function listAgents() {
  let agents = readJson(AGENTS_PATH, null);
  let migrated = false;
  if (!agents?.length) {
    agents = [defaultAgent()];
    migrated = true;
  }
  if (!agents.some(agent => agent.builtin === 'covey')) {
    const first = agents[0];
    // 旧版无来源标记，仅迁移未定制的预置角色，避免锁定同名自建角色。
    if (first.user_id === 'local' && ['Corey', 'Covey', LEGACY_AGENT_NAME, PREVIOUS_AGENT_NAME, 'Tora'].includes(first.data?.name)
      && !first.data.system_prompt && !first.data.personality && !first.data.avatar) {
      first.builtin = 'covey';
      first.data.name = 'Covey';
      first.editable = false;
      first.updated_at = now();
    } else agents.unshift(defaultAgent());
    migrated = true;
  }
  for (const agent of agents) {
    if (agent.builtin === 'covey' && (agent.editable !== false || agent.data.name !== 'Covey')) {
      agent.editable = false;
      agent.data.name = 'Covey';
      migrated = true;
    }
    if (typeof agent.data.name !== 'string' || !agent.data.name.trim()) {
      agent.data.name = 'Agent';
      migrated = true;
    }
    if (agent.data.system_prompt !== undefined && typeof agent.data.system_prompt !== 'string') {
      agent.data.system_prompt = '';
      migrated = true;
    }
    if (agent.role_version !== 2) {
      agent.role_version = 2;
      migrated = true;
    }
    if (!agent.data.review_config) {
      agent.data.review_config = { enabled: false, max_rounds: 1, min_tool_calls: 1, only_after_mutation: true };
      migrated = true;
    }
  }
  const builtinIndex = agents.findIndex(agent => agent.builtin === 'covey');
  if (builtinIndex > 0) {
    agents.unshift(...agents.splice(builtinIndex, 1));
    migrated = true;
  }
  if (migrated) writeJson(AGENTS_PATH, agents);
  return agents;
}

export function getAgent(id) {
  return listAgents().find((a) => a.id === id) || null;
}

export function createAgent(data) {
  const agents = listAgents();
  const agent = {
    id: uid(), created_at: now(), updated_at: now(), user_id: 'local', editable: true, role_version: 2,
    data: {
      name: data.name || 'Agent',
      avatar: data.avatar || null,
      personality: data.personality || '',
      chat_model_config: data.chat_model_config ? structuredClone(data.chat_model_config) : null,
      system_prompt: data.system_prompt || '',
      context_config: { trigger_ratio: 0.8, reserve_ratio: 0.2, tool_result_limit: 6000, ...(data.context_config || {}) },
      react_config: { max_iters: 40, stop_on_reject: true, ...(data.react_config || {}) },
      review_config: { enabled: false, max_rounds: 1, min_tool_calls: 1, only_after_mutation: true, ...(data.review_config || {}) },
      invite_config: { invitable: false, invite_description: null, ...(data.invite_config || {}) }
    }
  };
  agents.push(agent);
  writeJson(AGENTS_PATH, agents);
  return agent;
}

export function updateAgent(id, patch) {
  const agents = listAgents();
  const i = agents.findIndex((a) => a.id === id);
  if (i < 0) return null;
  if (!agents[i].editable) throw Object.assign(new Error('角色为只读'), { status: 403 });
  const data = { ...agents[i].data };
  for (const k of ['name', 'system_prompt', 'avatar', 'personality', 'chat_model_config']) {
    if (patch[k] !== undefined) data[k] = structuredClone(patch[k]);
  }
  for (const k of ['context_config', 'react_config', 'review_config', 'invite_config']) {
    if (patch[k] !== undefined) data[k] = { ...data[k], ...patch[k] };
  }
  agents[i] = { ...agents[i], data, updated_at: now() };
  writeJson(AGENTS_PATH, agents);
  return agents[i];
}

export function deleteAgent(id) {
  const current = listAgents();
  if (current.some(agent => agent.id === id && !agent.editable)) throw Object.assign(new Error('角色为只读'), { status: 403 });
  const agents = current.filter((a) => a.id !== id);
  writeJson(AGENTS_PATH, agents);
  // 该 agent 的会话一并删除
  for (const s of listSessionRecords().filter((s) => s.agent_id === id)) deleteSession(s.id);
  return true;
}

// ---------- Credentials（自接入模型：openai_compatible = base_url + api_key）----------
export function listCredentials() {
  return readJson(CREDS_PATH, []);
}

export function createCredential(data) {
  const creds = listCredentials();
  const cred = { id: uid(), created_at: now(), updated_at: now(), user_id: 'local', editable: true, data };
  creds.push(cred);
  writeJson(CREDS_PATH, creds);
  return cred;
}

export function updateCredential(id, data) {
  const creds = listCredentials();
  const i = creds.findIndex((c) => c.id === id);
  if (i < 0) return null;
  creds[i] = { ...creds[i], data: { ...creds[i].data, ...data }, updated_at: now() };
  writeJson(CREDS_PATH, creds);
  return creds[i];
}

export function deleteCredential(id) {
  writeJson(CREDS_PATH, listCredentials().filter((c) => c.id !== id));
  return true;
}

export function getCredential(id) {
  return listCredentials().find((c) => c.id === id) || null;
}

// ---------- Skills（用户已安装的技能库，install 时落盘 SKILL.md）----------
/**
 * SkillView 结构与前端 types.ts 严格对齐：
 *   id, name, enabled, display_name, description, tags, author, icon_url, url,
 *   hub_id, card_id, version, markdown（仅 detail 时设置）
 *
 * markdown 不与 enabled / display_name 等轻量字段混在同一文件 ——
 * 若「详情懒加载」之后引入缓存层，可只写 detail.json；当下落到同一文件
 * 以减少读写。读者用 listSkills() 不返回 markdown，命中一个 null 字段的代价
 * 可忽略（i18n / 列表行不读它）。
 */
function readSkillsDb() {
  const db = readJson(SKILLS_PATH, null);
  if (!db || typeof db !== 'object') return { skills: [] };
  if (!Array.isArray(db.skills)) return { skills: [] };
  return db;
}
function writeSkillsDb(db) {
  writeJson(SKILLS_PATH, db);
}

/** 用 (hub_id + card_id) 查重；同名 name 冲突返回 null 留给上层决定。 */
export function findSkillByCardId(hubId, cardId) {
  return readSkillsDb().skills.find((s) => s.hub_id === hubId && s.card_id === cardId) || null;
}

/** List all installed skills. Returns SkillView[] — markdown stripped for size. */
export function listSkills() {
  return readSkillsDb().skills.map(({ markdown, ...view }) => view);
}

export function getSkill(id) {
  return readSkillsDb().skills.find((s) => s.id === id) || null;
}

export function setSkillEnabled(id, enabled) {
  const db = readSkillsDb();
  const skill = db.skills.find(row => row.id === id);
  if (!skill) return null;
  if ((skill.enabled !== false) !== enabled) {
    skill.enabled = enabled;
    writeSkillsDb(db);
  }
  const { markdown, ...view } = skill;
  return { ...view, enabled };
}

function requireUniqueSkillName(db, name) {
  const conflict = db.skills.find(skill => skill.name === name);
  if (!conflict) return;
  const err = new Error('name conflict');
  err.code = 'NAME_CONFLICT';
  err.existing = conflict;
  throw err;
}

/**
 * Install 落盘：把 hub card 转成 SkillView，自动拉一次 detail 拿 markdown（best-effort）。
 * 失败：name 冲突 → 抛 'NAME_CONFLICT'；其他 → 'CONFLICT'。
 *
 * @returns {{ created: boolean, skill: SkillView & { markdown?: string|null } }}
 */
export async function installSkill({ hub_id, card_id, name, display_name, description, description_zh, tags, author, icon_url, url, version, fetchMarkdown }) {
  const desiredName = name || card_id || 'skill';
  requireUniqueSkillName(readSkillsDb(), desiredName);

  let markdown = null;
  if (typeof fetchMarkdown === 'function') {
    try { markdown = await fetchMarkdown(); } catch { /* markdown 拉不到不阻塞安装 */ }
  }

  const db = readSkillsDb();
  requireUniqueSkillName(db, desiredName);

  const skill = {
    id: uid(),
    name: desiredName,
    enabled: true,
    display_name: display_name || desiredName,
    description: description || '',
    description_zh: description_zh || null,
    tags: Array.isArray(tags) ? tags.slice(0, 8) : [],
    author: author || null,
    icon_url: icon_url || null,
    url: url || null,
    hub_id,
    card_id,
    version: version || null,
    installed_at: now(),
    markdown,
  };
  db.skills.push(skill);
  writeSkillsDb(db);
  return skill;
}

export function deleteSkill(id) {
  const db = readSkillsDb();
  const before = db.skills.length;
  db.skills = db.skills.filter((s) => s.id !== id);
  if (db.skills.length === before) return false;
  writeSkillsDb(db);
  return true;
}

/**
 * 把已安装 skill 的 markdown 缓存兜底：上层拿到 list 但又要 SKILL.md 时调它。
 * 若已有 markdown 直接返回；若网络不可达返回现有库的（可能为 null）。
 */
export async function loadSkillMarkdown(id, fetcher) {
  const skill = getSkill(id);
  if (!skill) return null;
  if (skill.markdown) return skill.markdown;
  if (typeof fetcher !== 'function') return null;
  try {
    const md = await fetcher();
    const db = readSkillsDb();
    const i = db.skills.findIndex(row => row.id === id);
    if (i < 0) return null;
    if (db.skills[i].markdown) return db.skills[i].markdown;
    if (typeof md === 'string' && md.length > 0) {
      db.skills[i] = { ...db.skills[i], markdown: md };
      writeSkillsDb(db);
    }
    return md;
  } catch {
    return null;
  }
}

/**
 * 本地导入技能：把磁盘上的一个技能文件夹（含 SKILL.md）收进技能库。
 *
 * 路径来自用户在原生对话框里亲手选的目录（Electron 壳层桥），与
 * lspServers 同级信任。SKILL.md 的 YAML frontmatter 做轻量解析
 * （name / display_name / description / version / tags，够用即可，
 * 不引入 yaml 依赖 —— core 零依赖纪律）。
 *
 * 失败：目录不存在 / 没有 SKILL.md / name 冲突，都抛带 code 的 Error。
 */
export function importSkillFromLocal({ path } = {}) {
  if (typeof path !== 'string' || !isAbsolute(path)) {
    const err = new Error('需要本地文件夹的绝对路径');
    err.code = 'INVALID_PATH';
    throw err;
  }
  const root = resolve(path);
  let stat;
  try { stat = statSync(root); } catch {
    const err = new Error(`目录不存在：${root}`);
    err.code = 'INVALID_PATH';
    throw err;
  }
  if (!stat.isDirectory()) {
    const err = new Error(`不是一个文件夹：${root}`);
    err.code = 'INVALID_PATH';
    throw err;
  }
  const mdPath = join(root, 'SKILL.md');
  if (!existsSync(mdPath)) {
    const err = new Error('文件夹里没有 SKILL.md —— 这不是有效的技能目录');
    err.code = 'NO_SKILL_MD';
    throw err;
  }
  const raw = readFileSync(mdPath, 'utf8').slice(0, 200_000);

  // 轻量 frontmatter：只认 "---" 围栏里 key: value 的扁平行
  const fm = {};
  const m = /^---\r?\n([\s\S]*?)\r?\n---/.exec(raw);
  if (m) {
    for (const line of m[1].split('\n')) {
      const kv = /^([A-Za-z_][\w-]*)\s*:\s*(.+?)\s*$/.exec(line);
      if (kv) fm[kv[1].toLowerCase()] = kv[2].replace(/^["']|["']$/g, '');
    }
  }

  const base = basename(root);
  const rawName = (fm.name || base).trim().replace(/\s+/g, '-');
  const name = rawName.replace(/[^\w.-]/g, '-').slice(0, 64) || base;
  const db = readSkillsDb();
  requireUniqueSkillName(db, name);

  const tags = (fm.tags ? String(fm.tags).split(/[,，\s]+/).filter(Boolean) : []).slice(0, 8);
  const skill = {
    id: uid(),
    name,
    enabled: true,
    display_name: fm.display_name || fm.name || base,
    description: fm.description || '',
    description_zh: null,
    tags: tags.length ? tags : ['local'],
    author: fm.author || null,
    icon_url: null,
    url: null,
    hub_id: 'local',
    card_id: base,
    version: fm.version || null,
    installed_at: now(),
    markdown: raw,
  };
  db.skills.push(skill);
  writeSkillsDb(db);
  const { markdown, ...view } = skill;
  return view;
}

/** 全清（admin/reset 调用）。 */
export function resetSkills() {
  writeJson(SKILLS_PATH, { skills: [] });
  return { skills_cleared: true };
}

// ---------- Sessions ----------
function sessionPath(id) {
  if (!/^[\w-]+$/.test(id)) throw new Error('非法会话 ID');
  return join(SESSIONS_DIR, `${id}.json`);
}

function forkSnapshotPath(sessionId, replyId) {
  sessionPath(sessionId); // 与会话文件共用 ID 校验
  if (!/^[\w-]+$/.test(replyId)) throw new Error('非法回复 ID');
  return join(FORK_SNAPSHOTS_DIR, sessionId, `${replyId}.json.gz`);
}

/** 完成一轮后保存真实模型上下文与任务状态；压缩历史不再破坏旧轮次的分支边界。 */
export function saveForkSnapshot(session, replyId) {
  const target = forkSnapshotPath(session.id, replyId);
  mkdirSync(join(FORK_SNAPSHOTS_DIR, session.id), { recursive: true, mode: 0o700 });
  const temp = `${target}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temp, gzipSync(JSON.stringify({ internal: session.internal, state: session.state, config: session.config })), { mode: 0o600 });
    renameSync(temp, target);
  } catch (error) { rmSync(temp, { force: true }); throw error; }
}

function loadForkSnapshot(sessionId, replyId) {
  try { return JSON.parse(gunzipSync(readFileSync(forkSnapshotPath(sessionId, replyId))).toString('utf8')); }
  catch { return null; }
}

export function defaultModelConfig(cfg) {
  return {
    type: 'openai_compatible',
    credential_id: '', // 空 = 直接用 ~/.tora/config.json（CLI 同源配置）
    model: cfg.model,
    parameters: {}
  };
}

export function createSessionRecord({ agent_id, chat_model_config, fallback_chat_model_config, coveyCfg, workspace_id, cwd, origin, team_id }) {
  mkdirSync(SESSIONS_DIR, { recursive: true });
  const id = uid();
  const t = now();
  const record = {
    id, created_at: t, updated_at: t, user_id: 'local',
    agent_id,
    origin: origin || { type: 'user' },
    team_id: team_id || null,
    config: {
      name: '',
      naming: { auto: true },
      chat_model_config: structuredClone(chat_model_config || getAgent(agent_id)?.data.chat_model_config || defaultModelConfig(coveyCfg)),
      fallback_chat_model_config: fallback_chat_model_config || null,
      tts_model_config: null,
      knowledge_config: null,
      workspace_id: workspace_id || 'default',
      cwd: cwd || null,
    },
    // 权限模式默认 default（写/执行会弹确认卡片）。
    // 之所以历史上是 bypass：当初 HITL 还没落地，default 会被当成 deny 用，
    // 于是干脆默认放行。现在确认卡片链路已经打通，default 才是合理默认值
    // —— 用户在模式选择器里随时可以放宽到 accept_edits / bypass。
    state: { permission_mode: 'default' },
    // covey 内部：OpenAI 格式消息（供 runAgent），display 为 agentscope Msg[]
    internal: [],
    display: []
  };
  writeJson(sessionPath(id), record);
  return record;
}

export function listSessionRecords() {
  if (!existsSync(SESSIONS_DIR)) return [];
  return readdirSync(SESSIONS_DIR)
    .filter((f) => f.endsWith('.json'))
    .map((f) => loadSessionRecord(f.slice(0, -'.json'.length)))
    .filter(Boolean)
    .sort((a, b) => (a.updated_at < b.updated_at ? 1 : -1));
}

function replayJournal(record) {
  const { events, legacyOffset, v2Offset } = readSessionEvents(record.id, record);
  if (events.length) {
    // Keep the compatibility snapshot intact if a later event in this tail
    // is unsupported or belongs to another history.
    const draft = { ...record, display: record.display?.slice(), internal: record.internal?.slice() };
    projectSessionEvents(draft, events);
    Object.assign(record, draft);
  }
  record.__journal_offset = legacyOffset;
  record.__journal_v2_offset = v2Offset;
  if (v2Offset) record.__journal_version = JOURNAL_VERSION;
}

export function loadSessionRecord(id) {
  const p = sessionPath(id);
  if (!existsSync(p)) return null;
  let record;
  try {
    record = readSessionSnapshot(p);
  } catch { return null; }
  try {
    replayJournal(record);
    return record;
  } catch (error) {
    if (error.code !== 'SESSION_JOURNAL_CORRUPT') {
      Object.defineProperty(record, '__journal_readonly', { value: error });
    }
    console.warn(`[store] 会话 ${id} 事件日志读取失败，使用 JSON 快照: ${error?.message || error}`);
    return record;
  }
}

/** Permission updates write the JSON snapshot atomically. Transcript events do not change state. */
export function createSessionPermissionReader(id) {
  const path = sessionPath(id);
  let revision = null;
  let mode = 'default';
  return () => {
    try {
      const stat = statSync(path, { bigint: true });
      const current = `${stat.dev}:${stat.ino}:${stat.size}:${stat.mtimeNs}:${stat.ctimeNs}`;
      if (current !== revision) {
        const { state } = JSON.parse(readFileSync(path, 'utf8'));
        mode = state?.permission_mode ?? state?.permission_context?.mode ?? 'default';
        revision = current;
      }
      return mode;
    } catch {
      revision = null;
      mode = 'default';
      return mode;
    }
  };
}

export function saveSessionRecord(record) {
  assertWritableSession(record.id, record);
  try {
    replayJournal(record);
  } catch (error) {
    if (error.code !== 'SESSION_JOURNAL_CORRUPT') throw error;
    // Keep the damaged log for manual recovery, then let the intact JSON
    // snapshot become the new baseline instead of making the session unwritable.
    const path = error.path;
    const backup = `${path}.corrupt-${Date.now()}`;
    if (existsSync(path)) renameSync(path, backup);
    if (path === sessionEventPath(record.id, 1)) record.__journal_offset = 0;
    else record.__journal_v2_offset = 0;
    console.warn(`[store] 会话 ${record.id} 事件日志损坏，已隔离为 ${basename(backup)}: ${error?.message || error}`);
  }
  record.updated_at = now();
  writeJson(sessionPath(record.id), record);
  return record;
}

export function deleteSession(id) {
  const p = sessionPath(id);
  if (existsSync(p)) unlinkSync(p);
  for (const version of [1, JOURNAL_VERSION]) {
    const journal = sessionEventPath(id, version);
    if (existsSync(journal)) unlinkSync(journal);
  }
  rmSync(join(FORK_SNAPSHOTS_DIR, id), { recursive: true, force: true });
  deleteSessionToolOutputs(id);
  return true;
}

// ---------- 会话检索 / 分支 / 导出 ----------
//
// 会话原本是 ~/.tora/asapi/sessions/*.json 平铺文件：没有索引、不能搜索、
// 不能从某一轮 fork 重来。这里补上最小可用的三件事（零依赖，直接扫目录；
// 单个用户几十~几百个会话的量级下，扫描比维护索引更省事也更不容易不一致）。

const displayTextOf = (record) =>
  (record.display || [])
    .map((m) => (Array.isArray(m.content)
      ? m.content.filter((b) => b.type === 'text').map((b) => b.text).join(' ')
      : String(m.content ?? '')))
    .join('\n');

/**
 * 全文搜索会话。
 * @param {string} q 关键词（不区分大小写；多个词按 AND 匹配）
 * @param {{agent_id?:string, limit?:number}} [opts]
 */
export function searchSessions(q, { agent_id, limit = 50 } = {}) {
  const terms = String(q || '').toLowerCase().split(/\s+/).filter(Boolean);
  if (!terms.length) return [];
  const out = [];
  for (const rec of listSessionRecords()) {
    if (agent_id && rec.agent_id !== agent_id) continue;
    const hay = `${rec.config?.name || ''}\n${displayTextOf(rec)}`.toLowerCase();
    if (!terms.every((t) => hay.includes(t))) continue;
    // 摘一段命中上下文，方便前端直接展示
    const text = displayTextOf(rec);
    const first = terms[0];
    const at = text.toLowerCase().indexOf(first);
    out.push({
      id: rec.id,
      agent_id: rec.agent_id,
      name: rec.config?.name || '(未命名)',
      updated_at: rec.updated_at,
      message_count: (rec.display || []).length,
      snippet: at >= 0
        ? `${at > 40 ? '…' : ''}${text.slice(Math.max(0, at - 40), at + 120).replace(/\s+/g, ' ').trim()}${at + 120 < text.length ? '…' : ''}`
        : ''
    });
    if (out.length >= limit) break;
  }
  return out.sort((a, b) => (a.updated_at < b.updated_at ? 1 : -1));
}

/**
 * 从某一轮 fork 出新会话。
 * @param {string} id 源会话
 * @param {{upto?:number, name?:string}} [opts]
 *   upto = 保留 display 的前 N 条消息（一个"轮"≈ user + assistant 两条）。
 *          缺省 = 原样全量复制（等于"另存为"）。
 * @returns {{id:string}|null}
 */
export function forkSession(id, { upto, name } = {}) {
  const src = loadSessionRecord(id);
  if (!src) return null;
  if (src.__journal_readonly) return { error: src.__journal_readonly.message };
  const display = Array.isArray(src.display) ? src.display : [];
  const internal = Array.isArray(src.internal) ? src.internal : [];
  const keep = Number.isFinite(upto) ? Math.max(0, Math.min(Math.floor(upto), display.length)) : display.length;

  let snapshot = null;
  if (keep < display.length) {
    if (keep > 0 && display[keep - 1]?.role !== 'assistant') {
      return { error: '只能从已完成的助手回复处分支，请选中该轮回复。' };
    }
    snapshot = keep === 0 ? { internal: [], state: { permission_mode: 'default' } }
      : loadForkSnapshot(id, display[keep - 1].id);
    if (!snapshot || !Array.isArray(snapshot.internal)) {
      return { error: '该历史轮次没有精确上下文快照，无法安全地从此处创建分支。' };
    }
  }

  const sourceConfig = snapshot?.config ?? src.config;
  const record = createSessionRecord({
    agent_id: src.agent_id,
    chat_model_config: sourceConfig?.chat_model_config || null,
    fallback_chat_model_config: sourceConfig?.fallback_chat_model_config || null,
    coveyCfg: loadConfig(),
    cwd: sourceConfig?.cwd || null,
  });
  record.config.name = name || `${src.config?.name || '会话'}（分支）`;
  record.config.naming = { auto: false };
  record.state = { ...(snapshot?.state ?? src.state ?? {}) };
  record.display = display.slice(0, keep).map((m) => JSON.parse(JSON.stringify(m)));
  record.internal = (snapshot?.internal ?? internal).map((m) => JSON.parse(JSON.stringify(m)));
  try {
    saveSessionRecord(record);
    const references = new Set(record.internal.map(message => message.tool_metadata?.tool_output_id).filter(Boolean));
    for (const message of record.display) {
      for (const block of message.content ?? []) {
        if (block.type === 'tool_result' && block.metadata?.tool_output_id) references.add(block.metadata.tool_output_id);
      }
    }
    copySessionToolOutputs(id, record.id, references);
    for (const message of record.display) {
      if (message.role !== 'assistant' || !message.id) continue;
      const source = forkSnapshotPath(id, message.id);
      if (!existsSync(source)) continue;
      const target = forkSnapshotPath(record.id, message.id);
      mkdirSync(join(FORK_SNAPSHOTS_DIR, record.id), { recursive: true, mode: 0o700 });
      copyFileSync(source, target);
    }
  } catch (error) {
    deleteSession(record.id);
    return { error: `复制分支快照失败：${error?.message || String(error)}` };
  }
  return { id: record.id, name: record.config.name, messages: record.display.length };
}

/** 导出会话为 markdown 或 json */
export function exportSession(id, format = 'md') {
  const rec = loadSessionRecord(id);
  if (!rec) return null;
  if (format === 'json') return { format: 'json', body: JSON.stringify(rec, null, 2) };
  const lines = [
    `# ${rec.config?.name || '会话'}`,
    '',
    `- 会话 ID: \`${rec.id}\``,
    `- 创建: ${rec.created_at}`,
    `- 更新: ${rec.updated_at}`,
    `- 工作目录: ${rec.config?.cwd || '(未设置)'}`,
    `- 权限模式: ${rec.state?.permission_mode || rec.state?.permission_context?.mode || '(默认)'}`,
    '',
    '---',
    ''
  ];
  for (const m of rec.display || []) {
    const who = m.role === 'user' ? '## 用户' : '## 助手';
    lines.push(who, '');
    for (const b of Array.isArray(m.content) ? m.content : []) {
      if (b.type === 'text') lines.push(b.text, '');
      else if (b.type === 'tool_call') lines.push('```tool_call', `${b.name} ${b.input || ''}`.slice(0, 2000), '```', '');
      else if (b.type === 'tool_result') {
        const t = Array.isArray(b.output)
          ? b.output.filter((o) => o.type === 'text').map((o) => o.text).join('\n')
          : String(b.output ?? '');
        lines.push(`<details><summary>工具结果 ${b.name || ''} (${b.state})</summary>`, '', '```', t.slice(0, 4000), '```', '', '</details>', '');
      }
    }
  }
  return { format: 'md', body: lines.join('\n') };
}

// ---------- 权限规则（允许清单）----------
// ConfirmCard 的 suggested_rules 结构 → 落盘到 ~/.tora/config.json 的
// permissionRules，由 agent.js 的 decidePermission 查表。这样"这条命令以后
// 都别问我"才是真的持久有效，而不是只在当前这一轮的内存里。

export function listPermissionRules() {
  const list = loadConfig().permissionRules;
  return Array.isArray(list) ? list : [];
}

export function addPermissionRule(rule) {
  if (!rule || typeof rule !== 'object' || !rule.tool_name) return null;
  const clean = {
    tool_name: canonicalToolName(rule.tool_name),
    rule_content: rule.rule_content == null ? null : String(rule.rule_content),
    behavior: ['allow', 'deny', 'ask'].includes(rule.behavior) ? rule.behavior : 'allow',
    source: rule.source || 'userSettings'
  };
  if (!clean.tool_name) return null;
  const list = listPermissionRules();
  const dup = list.findIndex((r) => r.tool_name === clean.tool_name
    && (r.rule_content ?? null) === clean.rule_content && r.behavior === clean.behavior);
  if (dup >= 0) return list[dup];
  list.push(clean);
  saveConfig({ permissionRules: list });
  return clean;
}

/** 按下标或精确匹配删除规则 */
export function deletePermissionRule({ index, rule }) {
  const list = listPermissionRules();
  let idx = -1;
  if (Number.isFinite(index)) idx = index;
  else if (rule) {
    const want = canonicalToolName(rule.tool_name);
    idx = list.findIndex((r) => r.tool_name === want
      && (r.rule_content ?? null) === (rule.rule_content ?? null)
      && r.behavior === (rule.behavior || 'allow'));
  }
  if (idx < 0 || idx >= list.length) return false;
  list.splice(idx, 1);
  saveConfig({ permissionRules: list });
  return true;
}

export function clearPermissionRules() {
  saveConfig({ permissionRules: [] });
  return true;
}

/**
 * 清空全部数据（会话 + 凭证 + Agent 重置回默认）。
 * 供设置窗口的"清空所有数据"使用。
 * @returns {{sessions:number, credentials:number, agents:number}} 删除计数
 */export function resetAll() {
  const sessions = listSessionRecords().length;
  if (existsSync(SESSIONS_DIR)) {
    for (const f of readdirSync(SESSIONS_DIR)) {
      if (f.endsWith('.json')) { try { unlinkSync(join(SESSIONS_DIR, f)); } catch { /* 忽略单个失败 */ } }
    }
  }
  rmSync(FORK_SNAPSHOTS_DIR, { recursive: true, force: true });
  clearSessionToolOutputs();
  const credentials = listCredentials().length;
  if (existsSync(CREDS_PATH)) { try { unlinkSync(CREDS_PATH); } catch { /* 忽略 */ } }
  const agents = listAgents().length;
  if (existsSync(AGENTS_PATH)) { try { unlinkSync(AGENTS_PATH); } catch { /* 忽略 */ } }
  // 下次 listAgents() 会自动重建默认 Agent
  listAgents();
  // Skills 库同样清掉
  const skills = listSkills().length;
  if (existsSync(SKILLS_PATH)) { try { unlinkSync(SKILLS_PATH); } catch { /* 忽略 */ } }
  return { sessions, credentials, agents, skills };
}
