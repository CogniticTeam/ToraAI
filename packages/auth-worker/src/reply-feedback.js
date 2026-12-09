const ready = new WeakMap();
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const REASONS = new Set(['unsafe', 'inaccurate', 'unhelpful', 'other']);
const response = (data, status = 200) => Response.json(data, {status, headers: {
  'cache-control': 'no-store', 'access-control-allow-origin': '*',
}});

async function ensure(db) {
  if (!ready.has(db)) {
    const work = db.batch([
      db.prepare(`CREATE TABLE IF NOT EXISTS reply_feedback (
        id TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        conversation_id TEXT NOT NULL, message_id TEXT NOT NULL, version_id TEXT NOT NULL,
        model_id TEXT NOT NULL, rating INTEGER NOT NULL CHECK(rating IN (-1,0,1)),
        reasons TEXT NOT NULL, comment TEXT NOT NULL, question TEXT NOT NULL, answer TEXT NOT NULL,
        created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
        UNIQUE(user_id, conversation_id, message_id, version_id)
      )`),
      db.prepare('CREATE INDEX IF NOT EXISTS reply_feedback_updated ON reply_feedback(updated_at DESC, id)'),
      db.prepare('CREATE INDEX IF NOT EXISTS reply_feedback_user ON reply_feedback(user_id, updated_at DESC)'),
    ]).catch(error => { ready.delete(db); throw error; });
    ready.set(db, work);
  }
  await ready.get(db);
}

async function readBody(request) {
  if (Number(request.headers.get('content-length') || 0) > 131072) throw new Error('size');
  const reader = request.body?.getReader();
  if (!reader) throw new Error('json');
  const chunks = []; let length = 0;
  try {
    while (true) {
      const {done, value} = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > 131072) { await reader.cancel(); throw new Error('size'); }
      chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  const bytes = new Uint8Array(length); let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  const body = JSON.parse(new TextDecoder().decode(bytes));
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error('json');
  return body;
}

export async function handleReplyFeedback(request, env, user) {
  if (!user || !Number.isSafeInteger(user.id) || user.id <= 0 || user.banned) return response({detail: '请先登录'}, 401);
  let body;
  try { body = await readBody(request); }
  catch (error) { return response({detail: '反馈内容无效'}, error.message === 'size' ? 413 : 422); }
  const {conversation_id, message_id, version_id, model_id, rating, reasons, comment, question, answer} = body;
  if (![conversation_id, message_id, version_id].every(value => typeof value === 'string' && UUID.test(value)) ||
      typeof model_id !== 'string' || model_id.length > 256 ||
      !Number.isInteger(rating) || ![-1, 0, 1].includes(rating) ||
      !Array.isArray(reasons) || reasons.length > 4 || !reasons.every(value => REASONS.has(value)) ||
      typeof comment !== 'string' || [...comment].length > 2000 ||
      typeof question !== 'string' || [...question].length > 4000 ||
      typeof answer !== 'string' || [...answer].length > 20000) {
    return response({detail: '反馈字段无效'}, 422);
  }
  if (rating === -1 && reasons.length === 0 && !comment.trim()) return response({detail: '请选择原因或填写反馈'}, 422);
  await ensure(env.DB);
  const now = new Date().toISOString();
  await env.DB.prepare(`INSERT INTO reply_feedback
    (id,user_id,conversation_id,message_id,version_id,model_id,rating,reasons,comment,question,answer,created_at,updated_at)
    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
    ON CONFLICT(user_id,conversation_id,message_id,version_id) DO UPDATE SET
    rating=excluded.rating,reasons=excluded.reasons,comment=excluded.comment,
    question=excluded.question,answer=excluded.answer,model_id=excluded.model_id,updated_at=excluded.updated_at`
  ).bind(crypto.randomUUID(), user.id, conversation_id.toLowerCase(), message_id.toLowerCase(), version_id.toLowerCase(), model_id,
    rating, JSON.stringify(rating === -1 ? [...new Set(reasons)] : []), rating === -1 ? comment.trim() : '',
    question, answer, now, now).run();
  const saved = await env.DB.prepare(`SELECT id,rating FROM reply_feedback
    WHERE user_id=? AND conversation_id=? AND message_id=? AND version_id=?`
  ).bind(user.id, conversation_id.toLowerCase(), message_id.toLowerCase(), version_id.toLowerCase()).first();
  return response({ok: true, id: saved.id, rating: saved.rating});
}

// The worker's existing /admin/* authentication must run before this handler.
export async function handleAdminReplyFeedback(request, env) {
  await ensure(env.DB);
  const params = new URL(request.url).searchParams;
  const raw = params.get('user_id');
  if (raw && !/^[1-9]\d{0,14}$/.test(raw)) return response({detail: '账号无效'}, 422);
  const rating = params.get('rating');
  if (rating && !['-1', '1'].includes(rating)) return response({detail: '评价类型无效'}, 422);
  const offset = Math.min(10000, Math.max(0, Number.parseInt(params.get('offset') || '0', 10) || 0));
  const filter = (raw ? ' AND f.user_id=?' : '') + (rating ? ' AND f.rating=?' : '');
  const values = [...(raw ? [Number(raw)] : []), ...(rating ? [Number(rating)] : []), offset];
  const {results} = await env.DB.prepare(`SELECT f.*,u.email,u.username FROM reply_feedback f
    JOIN users u ON u.id=f.user_id WHERE f.rating<>0${filter}
    ORDER BY f.updated_at DESC,f.id DESC LIMIT 50 OFFSET ?`).bind(...values).all();
  return response({feedback: results.map(row => ({...row, reasons: JSON.parse(row.reasons)})),
    nextOffset: results.length === 50 ? offset + 50 : null});
}
