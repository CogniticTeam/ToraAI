// Live-server layer: rotate and roll back official model channel keys, and make every feature that
// uses an official key (DeepSeek speech, iOS official models) follow the channel key.
// Self-contained (the live bundle exports nothing); it reads/writes the same `official_model_catalog`
// row and AES-GCM format (key bound to the channel id) as the bundle's own catalog code.
// Same behaviour as src/official-model-catalog.js on the local branch, limited to channel keys.

const json = (data, status = 200) => new Response(JSON.stringify(data), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store', 'access-control-allow-origin': '*' } });
const error = (message, status = 422) => Object.assign(Error(message), { status });
const bytesBase64 = bytes => btoa(String.fromCharCode(...bytes));
const base64Bytes = value => Uint8Array.from(atob(value), c => c.charCodeAt(0));

async function encryptionKey(env) {
  let raw; try { raw = base64Bytes(env.MODEL_CATALOG_ENCRYPTION_KEY || ''); } catch {}
  if (raw?.length !== 32) throw error('新的 API 密钥加密服务尚未配置', 503);
  return crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['encrypt', 'decrypt']);
}
async function encryptApiKey(env, id, value) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const cipher = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: new TextEncoder().encode(id) }, await encryptionKey(env), new TextEncoder().encode(value));
  return { iv: bytesBase64(iv), cipher: bytesBase64(new Uint8Array(cipher)) };
}
export async function channelApiKey(env, channel) {
  if (channel.keyCipher) {
    try {
      return new TextDecoder().decode(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: base64Bytes(channel.keyCipher.iv), additionalData: new TextEncoder().encode(channel.id) }, await encryptionKey(env), base64Bytes(channel.keyCipher.cipher)));
    } catch { throw error('API 渠道密钥暂不可用', 503); }
  }
  return channel.secretRef ? env[channel.secretRef] || '' : '';
}

/** The stored document exactly as saved (nothing filtered), so a write never drops other entries. */
async function readCatalog(env) {
  const row = await env.DB.prepare('SELECT revision,document FROM official_model_catalog WHERE id=1').bind().first();
  if (!row) throw error('模型目录暂不可用', 503);
  const doc = JSON.parse(row.document);
  if (!Array.isArray(doc.models) || !Array.isArray(doc.channels)) throw error('模型目录格式无效', 503);
  return { ...doc, revision: row.revision };
}
export function adminCatalog(catalog, env) {
  return {
    revision: catalog.revision, models: catalog.models.map(model => ({ ...model })),
    channels: catalog.channels.map(({ keyCipher, secretRef, previousKey, ...channel }) => ({ ...channel, keySet: !!keyCipher || !!env[secretRef], managedSecret: !!secretRef, previousKeySet: !!previousKey, ...(previousKey ? { previousKeySavedAt: previousKey.savedAt } : {}) })),
    encryptionReady: !!env.MODEL_CATALOG_ENCRYPTION_KEY,
  };
}
const currentKey = channel => channel?.keyCipher ? { keyCipher: channel.keyCipher } : channel?.secretRef ? { secretRef: channel.secretRef } : null;
async function writeCatalog(env, catalog, action, target, detail) {
  const revision = catalog.revision + 1, writeId = crypto.randomUUID(), now = Date.now();
  const { revision: _r, ...document } = catalog;
  const results = await env.DB.batch([
    env.DB.prepare('UPDATE official_model_catalog SET document=?,revision=?,write_id=?,updated_at=? WHERE id=1 AND revision=?').bind(JSON.stringify(document), revision, writeId, now, catalog.revision),
    env.DB.prepare('INSERT INTO official_catalog_audit(id,revision,action,target,detail,created_at) SELECT ?,?,?,?,?,? WHERE EXISTS(SELECT 1 FROM official_model_catalog WHERE id=1 AND write_id=?)').bind(writeId, revision, action, target, JSON.stringify(detail), now, writeId),
  ]);
  if (results[0]?.meta?.changes !== 1) throw error('配置已更新，请刷新后重试', 409);
  return revision;
}
function text(value, label, max = 120) { if (typeof value !== 'string' || !value.trim() || value.trim().length > max || /[\x00-\x1f]/.test(value)) throw error(label + '无效'); return value.trim(); }

export const isAdminKeyRotationPath = (path, method) => (path === '/admin/official-models' && method === 'GET') || /^\/admin\/model-channels\/[a-zA-Z0-9._-]{1,120}(?:\/rollback-key)?$/.test(path);

/**
 * GET  /admin/official-models                     catalog view, never keys or ciphertext
 * PATCH /admin/model-channels/:id                 {revision, apiKey?, name?, enabled?}; a new key keeps the old one as previousKey
 * POST /admin/model-channels/:id/rollback-key     {revision}; swaps current and previous key
 */
export async function handleAdminKeyRotation(request, env) {
  try {
    const path = new URL(request.url).pathname, catalog = await readCatalog(env);
    if (path === '/admin/official-models' && request.method === 'GET') return json(adminCatalog(catalog, env));
    const match = path.match(/^\/admin\/model-channels\/([a-zA-Z0-9._-]{1,120})(\/rollback-key)?$/);
    if (!match) return json({ detail: '接口不存在' }, 404);
    const id = match[1], rollback = !!match[2];
    if (request.method !== (rollback ? 'POST' : 'PATCH')) return json({ detail: '方法不允许' }, 405);
    const raw = await request.text(); if (raw.length > 65536) throw error('配置过大', 413);
    const body = JSON.parse(raw || '{}');
    if (!Number.isSafeInteger(body.revision) || body.revision !== catalog.revision) throw error('配置已被其他管理员修改，请刷新后重试', 409);
    const index = catalog.channels.findIndex(item => item.id === id), previous = catalog.channels[index];
    if (index < 0 || previous.deleted) throw error('配置不存在', 404);
    let next, action, detail;
    if (rollback) {
      const saved = previous.previousKey;
      if (!saved || (!saved.keyCipher && !saved.secretRef)) throw error('没有可回滚的上一个密钥', 409);
      if (saved.url !== previous.url) throw error('上一个密钥属于不同的 API 地址，不能回滚；请重新填写密钥', 409);
      const { keyCipher: _k, secretRef: _s, previousKey: _p, ...rest } = previous, current = currentKey(previous);
      next = { ...rest, ...(saved.keyCipher ? { keyCipher: saved.keyCipher } : { secretRef: saved.secretRef }), ...(current ? { previousKey: { ...current, url: previous.url, savedAt: Date.now() } } : {}) };
      if (next.keyCipher) await channelApiKey(env, next);
      action = 'channels:rollback-key'; detail = { id, name: next.name, url: next.url, enabled: next.enabled, apiKeyRolledBack: true };
    } else {
      const extra = Object.keys(body).filter(key => !['revision', 'apiKey', 'name', 'enabled'].includes(key));
      if (extra.length) throw error('此接口只能更换 API Key、名称和启用状态');
      next = { ...previous };
      if (body.name !== undefined) next.name = text(body.name, '渠道名称');
      if (body.enabled !== undefined) { if (typeof body.enabled !== 'boolean') throw error('渠道状态无效'); next.enabled = body.enabled; }
      if (body.apiKey !== undefined && typeof body.apiKey !== 'string') throw error('API Key 无效');
      const apiKey = body.apiKey?.trim();
      if (apiKey) {
        if (body.apiKey.length > 4096 || /[\r\n\x00]/.test(body.apiKey)) throw error('API Key 无效');
        next.keyCipher = await encryptApiKey(env, id, apiKey); delete next.secretRef;
        const prior = currentKey(previous); if (prior) next.previousKey = { ...prior, url: previous.url, savedAt: Date.now() };
      }
      action = 'channels:patch'; detail = { id, name: next.name, url: next.url, protocol: next.protocol, adapter: next.adapter, enabled: next.enabled, deleted: next.deleted, apiKeyChanged: !!apiKey };
    }
    catalog.channels[index] = next;
    const revision = await writeCatalog(env, catalog, action, id, detail);
    return json(adminCatalog({ ...catalog, revision }, env));
  } catch (e) { return json({ detail: e instanceof SyntaxError ? '配置 JSON 无效' : e.message }, e.status || 400); }
}

const deepSeekHost = url => { try { const parsed = new URL(url); return parsed.protocol === 'https:' && parsed.hostname === 'api.deepseek.com' && (!parsed.port || parsed.port === '443'); } catch { return false; } };
/** DEEPSEEK_API_KEY follows deepseek-flash's channel; other names the channel whose id is the lower-cased name. */
export async function secretChannel(env, secretName) {
  let catalog; try { catalog = await readCatalog(env); } catch { return null; }
  const live = channel => channel && !channel.deleted;
  if (secretName === 'DEEPSEEK_API_KEY') {
    const model = catalog.models.find(item => item.id === 'deepseek-flash' && !item.deleted);
    const channel = model && catalog.channels.find(item => item.id === model.channelId);
    if (live(channel) && deepSeekHost(channel.url)) return channel;
  }
  const channel = catalog.channels.find(item => item.id === secretName.toLowerCase());
  return live(channel) ? channel : null;
}
/** 1) key stored on the owning channel 2) the channel's env reference 3) env[secretName]. Undecryptable keys throw. */
export async function officialSecret(env, secretName) {
  const channel = await secretChannel(env, secretName);
  if (channel) { const key = await channelApiKey(env, channel); if (key) return key; }
  return env[secretName] || '';
}
/** iOS model definitions with the channel that owns their key, plus whether any key is available. */
export async function mobileModelsWithKeys(env, list) {
  const owners = new Map();
  for (const secret of new Set(list.map(model => model.secret))) owners.set(secret, await secretChannel(env, secret));
  const result = [];
  for (const model of list) {
    const owner = owners.get(model.secret);
    const channel = owner ? { ...owner, enabled: true, deleted: undefined } : model.channel;
    let available = false;
    try { available = !!(await channelApiKey(env, channel)) || !!env[model.secret]; } catch {}
    result.push(Object.defineProperty({ ...model, channel }, 'keyAvailable', { value: available, enumerable: false }));
  }
  return result;
}
