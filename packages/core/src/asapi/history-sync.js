// Chat-history sync between Covey for desktop and the iOS app through the account service.
//
// Everything leaves this machine encrypted (see history-sync-crypto.js); the server stores opaque
// records. A conversation is one header record plus one record per message, so two devices editing
// different messages never overwrite each other; for the same record the newer `updatedAt` wins and
// a deleted record leaves a tombstone.
//
//   Desktop task  → header {origin:'desktop', kind:'task'}; messages carry the visible text and a
//                   one-line summary of the tools a reply used (no diffs, files or screenshots).
//   iOS chat      → imported here as a session (origin type 'synced') so it can be continued.
//   iOS → task    → a user message with `run: true` in a desktop task starts a run on this machine;
//                   the pending record is replaced by the run's own messages.
//
// State lives in ~/.tora/history-sync.json. The sync key and the device's private key are stored
// through the host's protect/unprotect hooks (Electron safeStorage on desktop).
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import os from 'node:os';
import { TORA_DIR, loadConfig } from '../config.js';
import { createSessionRecord, deleteSession, getAgent, listAgents, listSessionRecords, loadSessionRecord, saveSessionRecord } from './store.js';
import { deleteDisplayedMessage } from './message-delete.js';
import { sessionHistoryKind } from '../session-mode.js';
import {
  b64u, deriveKeys, fromB64u, newDeviceKeys, newSyncKey, pairingCode, unwrapSyncKey, wrapSyncKey,
} from './history-sync-crypto.js';

const STATE_PATH = () => join(TORA_DIR, 'history-sync.json');
const TICK_MS = 15_000;
const PUSH_BATCH = 100;
const MAX_TEXT = 60_000;

let deps = {
  account: null,            // async (path, init) => Response, with the signed-in token
  protect: value => value,  // string → stored string
  unprotect: value => value,
  isRunning: () => false,
  startRun: null,           // ({sessionId, text}) => void
};
let timer = null;
let busy = null;
let lastError = null;
let lastSync = null;

export function configureHistorySync(next) { deps = { ...deps, ...next }; }

function loadState() {
  try { return existsSync(STATE_PATH()) ? JSON.parse(readFileSync(STATE_PATH(), 'utf8')) : {}; } catch { return {}; }
}
function saveState(state) {
  const path = STATE_PATH(), tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, JSON.stringify(state), { mode: 0o600 });
  renameSync(tmp, path);
}

async function api(path, init = {}) {
  if (!deps.account) throw Object.assign(new Error('未登录 Covey 账号'), { code: 'signed_out' });
  const response = await deps.account(path, {
    ...init,
    headers: { 'content-type': 'application/json', ...init.headers },
    ...(init.body !== undefined ? { body: JSON.stringify(init.body) } : {}),
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw Object.assign(new Error(data.detail || `HTTP ${response.status}`), { status: response.status, code: data.code });
  return data;
}

async function identity(state) {
  if (state.deviceId && state.publicKey && state.privateKey) return state;
  const keys = await newDeviceKeys();
  Object.assign(state, { deviceId: randomUUID(), publicKey: keys.publicKey, privateKey: deps.protect(keys.privateKey) });
  saveState(state);
  return state;
}
const deviceName = () => (os.hostname?.() || 'Mac').replace(/\.local$/, '').slice(0, 60);
const platform = () => (process.platform === 'darwin' ? 'macos' : process.platform === 'win32' ? 'windows' : 'linux');
const syncKeyOf = state => (state.syncKey ? fromB64u(deps.unprotect(state.syncKey)) : null);
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('base64url');

// ---------------------------------------------------------------- status and pairing

export async function historySyncStatus() {
  const state = loadState();
  const base = {
    enabled: !!state.enabled, joined: !!state.syncKey, running: !!timer, lastSync, lastError,
    deviceId: state.deviceId || null, code: state.publicKey ? await pairingCode(state.publicKey) : null,
  };
  if (!state.enabled) return base;
  try {
    const remote = await api(`/sync/status?device=${encodeURIComponent(state.deviceId)}`);
    const devices = await Promise.all((remote.devices || []).map(async device => ({
      id: device.device_id, name: device.name, platform: device.platform, trusted: device.trusted,
      current: device.device_id === state.deviceId, seenAt: device.seen_at,
      code: device.trusted ? null : await pairingCode(device.public_key),
    })));
    return { ...base, remoteEnabled: remote.enabled, bytes: remote.bytes, limit: remote.limit, devices };
  } catch (error) {
    return { ...base, error: error.message };
  }
}

/** Turns sync on. The first device creates the key; later ones wait for a trusted device's grant. */
export async function enableHistorySync() {
  const state = await identity(loadState());
  const remote = await api(`/sync/status?device=${encodeURIComponent(state.deviceId)}`);
  if (!remote.enabled) {
    const key = newSyncKey();
    const keys = await deriveKeys(key);
    await api('/sync/setup', { method: 'POST', body: { device: state.deviceId, publicKey: state.publicKey, keyCheck: keys.keyCheck, name: deviceName(), platform: platform() } });
    Object.assign(state, { enabled: true, syncKey: deps.protect(b64u(key)), since: 0, records: {}, sessions: {} });
  } else {
    await api('/sync/devices', { method: 'POST', body: { device: state.deviceId, publicKey: state.publicKey, name: deviceName(), platform: platform() } });
    Object.assign(state, { enabled: true, since: 0, records: {}, sessions: state.sessions || {} });
    if (state.syncKey && remote.keyCheck !== (await deriveKeys(syncKeyOf(state))).keyCheck) delete state.syncKey;
  }
  saveState(state);
  startHistorySync();
  void syncHistoryNow();
  return historySyncStatus();
}

/** Grants the sync key to a device after the person compared its pairing code. */
export async function approveHistorySyncDevice(target) {
  const state = loadState();
  const key = syncKeyOf(state);
  if (!state.enabled || !key) throw new Error('此设备尚未加入同步');
  const remote = await api(`/sync/status?device=${encodeURIComponent(state.deviceId)}`);
  const device = remote.devices?.find(item => item.device_id === target);
  if (!device) throw new Error('设备不存在');
  const wrapped = await wrapSyncKey(key, { privateKey: deps.unprotect(state.privateKey), targetPublicKey: device.public_key, targetDevice: target });
  await api('/sync/grants', { method: 'POST', body: { device: state.deviceId, target, targetKey: device.public_key, wrapped, senderKey: state.publicKey } });
  return historySyncStatus();
}

export async function removeHistorySyncDevice(target) {
  const state = loadState();
  await api(`/sync/devices/${encodeURIComponent(target)}?device=${encodeURIComponent(state.deviceId)}`, { method: 'DELETE' });
  return historySyncStatus();
}

/** Stops syncing here. `erase` also deletes the encrypted copy on the server for every device. */
export async function disableHistorySync({ erase = false } = {}) {
  const state = loadState();
  stopHistorySync();
  if (erase && state.syncKey) await api('/sync/reset', { method: 'POST', body: { device: state.deviceId } });
  else if (state.deviceId) await api(`/sync/devices/${encodeURIComponent(state.deviceId)}?device=${encodeURIComponent(state.deviceId)}`, { method: 'DELETE' }).catch(() => {});
  saveState({ deviceId: state.deviceId, publicKey: state.publicKey, privateKey: state.privateKey, enabled: false });
  return historySyncStatus();
}

async function joinIfGranted(state) {
  if (state.syncKey) return true;
  let grant;
  try { grant = await api(`/sync/grant?device=${encodeURIComponent(state.deviceId)}`); }
  catch (error) { if (error.code === 'grant_pending') return false; throw error; }
  const key = await unwrapSyncKey(grant.wrapped, { privateKey: deps.unprotect(state.privateKey), senderPublicKey: grant.senderKey, device: state.deviceId });
  const remote = await api(`/sync/status?device=${encodeURIComponent(state.deviceId)}`);
  if ((await deriveKeys(key)).keyCheck !== remote.keyCheck) throw new Error('同步密钥校验失败，请在已同步的设备上重新确认');
  state.syncKey = deps.protect(b64u(key));
  saveState(state);
  return true;
}

// ---------------------------------------------------------------- local ↔ records

const textOf = message => (Array.isArray(message.content) ? message.content : [])
  .filter(block => block?.type === 'text').map(block => block.text).join('\n\n').slice(0, MAX_TEXT);

function toolSummary(message) {
  const counts = new Map();
  for (const block of Array.isArray(message.content) ? message.content : []) {
    if (block?.type === 'tool_call') counts.set(block.name, (counts.get(block.name) || 0) + 1);
  }
  return [...counts].map(([name, count]) => (count > 1 ? `${name} ×${count}` : name)).join(' · ');
}

function syncedSessions() {
  return listSessionRecords().filter(record => sessionHistoryKind(record.config) === 'work'
    && ['user', 'synced'].includes(record.origin?.type || 'user') && !record.__journal_readonly);
}

/** Every record this machine would publish, keyed by record key. */
function localRecords(state) {
  const out = new Map();
  const conversationOf = Object.fromEntries(Object.entries(state.sessions || {}).map(([conversation, session]) => [session, conversation]));
  for (const record of syncedSessions()) {
    const conversation = conversationOf[record.id] || record.id;
    const synced = record.origin?.type === 'synced';
    out.set(`c:${conversation}`, {
      t: 'c', id: conversation, title: record.config?.name || '', origin: synced ? record.origin.from || 'ios' : 'desktop',
      kind: synced ? 'chat' : 'task', createdAt: record.created_at, updatedAt: record.title_updated_at || record.created_at,
    });
    for (const message of record.display || []) {
      if (!['user', 'assistant'].includes(message.role)) continue;
      if (message.role === 'assistant' && !message.finished_at) continue;
      const text = textOf(message), tools = message.role === 'assistant' ? toolSummary(message) : '';
      if (!text && !tools) continue;
      out.set(`m:${conversation}:${message.id}`, {
        t: 'm', conv: conversation, id: message.id, role: message.role, text, ...(tools ? { tools } : {}),
        createdAt: message.created_at, updatedAt: message.metadata?.synced_updated_at || message.finished_at || message.created_at,
        from: message.metadata?.synced_from || 'desktop',
        ...(message.finished_reason === 'error' ? { status: 'error' } : {}),
      });
    }
  }
  return out;
}

const comparable = ({ updatedAt, ...rest }) => rest;

async function push(state, keys) {
  state.records ||= {};
  const local = localRecords(state);
  const items = [], next = {};
  for (const [recordKey, value] of local) {
    const digest = hash(comparable(value));
    const known = state.records[recordKey];
    if (known?.hash === digest) continue;
    const id = known?.id || await keys.recordId(recordKey);
    // A changed header (a rename) is newer than every copy elsewhere; messages keep their own time.
    const updatedAt = value.t === 'c' ? new Date().toISOString() : value.updatedAt || new Date().toISOString();
    items.push({ recordKey, item: { id, payload: await keys.seal({ ...value, updatedAt }, id) }, digest });
  }
  // Records this machine had that are gone now were deleted here.
  for (const [recordKey, known] of Object.entries(state.records)) {
    if (!local.has(recordKey) && !known.deleted && known.local !== false) items.push({ recordKey, item: { id: known.id, deleted: true }, digest: null });
  }
  for (let start = 0; start < items.length; start += PUSH_BATCH) {
    const slice = items.slice(start, start + PUSH_BATCH);
    await api('/sync/push', { method: 'POST', body: { device: state.deviceId, items: slice.map(entry => entry.item) } });
    for (const entry of slice) {
      if (entry.digest) state.records[entry.recordKey] = { id: entry.item.id, hash: entry.digest };
      else delete state.records[entry.recordKey];
    }
    saveState(state);
  }
  return items.length;
}

function defaultAgent() {
  const agents = listAgents();
  return (agents.find(agent => agent.builtin) || agents[0])?.id;
}

function displayMessage(value) {
  const at = value.createdAt || new Date().toISOString();
  const text = value.text || (value.tools ? `（${value.tools}）` : '');
  return {
    id: value.id, name: value.role, role: value.role,
    content: [{ id: randomUUID(), type: 'text', text, created_at: at, finished_at: at }],
    metadata: { synced_from: value.from || 'ios', synced_updated_at: value.updatedAt },
    created_at: at, finished_at: value.updatedAt || at, finished_reason: value.status === 'error' ? 'error' : 'completed',
  };
}

function sessionFor(state, conversation) {
  const id = state.sessions?.[conversation] || conversation;
  return loadSessionRecord(id);
}

async function applyRecord(state, recordKey, value, runs) {
  if (value.t === 'c') {
    let record = sessionFor(state, value.id);
    if (!record) {
      if (value.origin === 'desktop') return; // A task deleted here; its tombstone is on the way.
      const agent = defaultAgent();
      if (!agent) return;
      record = createSessionRecord({ agent_id: agent, coveyCfg: loadConfig(), cwd: null, origin: { type: 'synced', from: value.origin || 'ios', conversation: value.id } });
      state.sessions = { ...state.sessions, [value.id]: record.id };
      record.created_at = value.createdAt || record.created_at;
    }
    if (value.title && value.title !== record.config.name) {
      record.config.name = String(value.title).slice(0, 120);
      record.config.naming = { auto: false };
      record.title_updated_at = value.updatedAt;
    }
    saveSessionRecord(record);
    return;
  }
  if (value.t !== 'm') return;
  const record = sessionFor(state, value.conv);
  if (!record) return;
  const existing = record.display?.find(message => message.id === value.id);
  if (existing) {
    // Text edits from another device; tool replies made here are never rewritten from a summary.
    const newer = String(value.updatedAt || '') > String(existing.metadata?.synced_updated_at || existing.finished_at || existing.created_at || '');
    if (newer && existing.metadata?.synced_from && textOf(existing) !== value.text) {
      Object.assign(existing, displayMessage(value));
      saveSessionRecord(record);
    }
    return;
  }
  if (value.run && value.role === 'user' && record.origin?.type !== 'synced') {
    runs.push({ sessionId: record.id, text: value.text, recordKey });
    return;
  }
  const message = displayMessage(value);
  record.display = [...(record.display || []), message].sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
  record.internal = [...(record.internal || []), { role: value.role, content: message.content[0].text }];
  saveSessionRecord(record);
}

function applyTombstone(state, recordKey) {
  if (recordKey.startsWith('c:')) {
    const conversation = recordKey.slice(2);
    const record = sessionFor(state, conversation);
    if (record && !deps.isRunning(record.id)) deleteSession(record.id);
    const sessions = { ...state.sessions };
    delete sessions[conversation];
    state.sessions = sessions;
    return;
  }
  const [, conversation, message] = recordKey.split(':');
  const record = sessionFor(state, conversation);
  if (record && !deps.isRunning(record.id)) deleteDisplayedMessage(record, message);
}

async function pull(state, keys) {
  state.records ||= {};
  const byId = new Map(Object.entries(state.records).map(([recordKey, known]) => [known.id, recordKey]));
  const runs = [];
  let changed = 0;
  for (;;) {
    const page = await api(`/sync/pull?device=${encodeURIComponent(state.deviceId)}&since=${state.since || 0}`);
    for (const item of page.items || []) {
      if (item.deleted) {
        const recordKey = byId.get(item.id);
        if (recordKey) { applyTombstone(state, recordKey); delete state.records[recordKey]; byId.delete(item.id); changed++; }
        continue;
      }
      let value;
      try { value = await keys.open(item.payload, item.id); } catch { continue; } // Not ours / corrupt.
      const recordKey = value.t === 'c' ? `c:${value.id}` : `m:${value.conv}:${value.id}`;
      if (await keys.recordId(recordKey) !== item.id) continue; // A record moved under another id.
      const digest = hash(comparable(value));
      if (state.records[recordKey]?.hash === digest) continue; // Our own push coming back.
      await applyRecord(state, recordKey, value, runs);
      state.records[recordKey] = { id: item.id, hash: digest, applied: true };
      byId.set(item.id, recordKey);
      changed++;
    }
    state.since = page.seq ?? state.since;
    if (!page.more) break;
  }
  // Remember applied records as this machine will publish them, so a field another device writes
  // differently (a date format, a missing summary) is not pushed straight back.
  if (changed) {
    const local = localRecords(state);
    for (const [recordKey, known] of Object.entries(state.records)) {
      const value = local.get(recordKey);
      if (value && known.applied) state.records[recordKey] = { id: known.id, hash: hash(comparable(value)) };
      else if (known.applied) state.records[recordKey] = { id: known.id, hash: known.hash };
    }
  }
  saveState(state);
  for (const run of runs) {
    if (deps.isRunning(run.sessionId) || !deps.startRun) continue; // Next tick retries.
    deps.startRun({ sessionId: run.sessionId, text: run.text });
    // The run records its own user message; the pending copy from the phone is replaced.
    const known = state.records[run.recordKey];
    if (known) { await api('/sync/push', { method: 'POST', body: { device: state.deviceId, items: [{ id: known.id, deleted: true }] } }); delete state.records[run.recordKey]; }
    saveState(state);
  }
  return changed;
}

export async function syncHistoryNow() {
  if (busy) return busy;
  busy = (async () => {
    const state = loadState();
    if (!state.enabled) return { skipped: true };
    try {
      if (!(await joinIfGranted(state))) { lastError = null; return { waiting: true }; }
      const keys = await deriveKeys(syncKeyOf(state));
      const pulled = await pull(state, keys);
      const pushed = await push(state, keys);
      lastSync = new Date().toISOString();
      lastError = null;
      return { pulled, pushed };
    } catch (error) {
      lastError = error.message;
      if (error.status === 404 && error.code === 'sync_disabled') saveState({ ...state, enabled: false, syncKey: undefined });
      return { error: error.message };
    }
  })().finally(() => { busy = null; });
  return busy;
}

export function startHistorySync() {
  if (timer || !loadState().enabled) return;
  timer = setInterval(() => { void syncHistoryNow(); }, TICK_MS);
  timer.unref?.();
}
export function stopHistorySync() {
  if (timer) clearInterval(timer);
  timer = null;
}
