// Covey chat-history sync for the regional API: an end-to-end encrypted record store.
//
// The server never sees a key or plaintext. Clients encrypt every record with the account's sync
// key (AES-256-GCM) and name it with an HMAC of its own id, so the server cannot tell which records
// belong to the same conversation. The server only orders records (a per-account sequence number),
// counts bytes against the account's quota, and relays the sync key between the account's devices:
//
//   1. The first device creates a random sync key, calls POST /sync/setup with a key check value
//      (HMAC of a fixed label) and registers itself as trusted.
//   2. A new device registers its P-256 public key (POST /sync/devices) and shows a pairing code
//      derived from that key. A trusted device lists it in GET /sync/status, the person compares
//      the code, and the trusted device posts the sync key wrapped for it (POST /sync/grants).
//   3. The new device fetches its grant, unwraps the key, and checks it against the key check value.
//
// Records: POST /sync/push upserts up to 200 records ({id, payload} or {id, deleted:true});
// GET /sync/pull?since=N returns records changed after N. Deleted records keep their id as a
// tombstone so other devices learn about the deletion. POST /sync/reset erases everything.
//
// Self-contained (no imports): copied next to the live bundle and wired in by patch.mjs.

const LIMIT_BYTES = 200 * 1024 * 1024;
const MAX_PAYLOAD = 256 * 1024;
const MAX_BATCH = 200;
const PULL_LIMIT = 500;
const MAX_DEVICES = 20;
const ID = /^[A-Za-z0-9_-]{16,128}$/;
const DEVICE = /^[A-Za-z0-9_-]{8,64}$/;
const B64 = /^[A-Za-z0-9_-]+$/;

const json = (body, status = 200) => new Response(JSON.stringify(body), {
	status, headers: { 'content-type': 'application/json; charset=utf-8', 'access-control-allow-origin': '*', 'cache-control': 'no-store' },
});
const fail = (code, detail, status = 400) => json({ code, detail }, status);

export const isHistorySyncPath = path => path === '/sync' || path.startsWith('/sync/');

const schemaReady = new WeakSet();
async function ensureSchema(db) {
	if (schemaReady.has(db)) return;
	await db.batch([
		db.prepare(`CREATE TABLE IF NOT EXISTS sync_spaces(
			user_id INTEGER PRIMARY KEY, key_check TEXT NOT NULL, seq INTEGER NOT NULL DEFAULT 0,
			bytes INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)`),
		db.prepare(`CREATE TABLE IF NOT EXISTS sync_records(
			user_id INTEGER NOT NULL, id TEXT NOT NULL, seq INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
			payload TEXT, size INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, PRIMARY KEY(user_id, id))`),
		db.prepare('CREATE INDEX IF NOT EXISTS sync_records_seq ON sync_records(user_id, seq)'),
		db.prepare(`CREATE TABLE IF NOT EXISTS sync_devices(
			user_id INTEGER NOT NULL, device_id TEXT NOT NULL, name TEXT NOT NULL, platform TEXT NOT NULL,
			public_key TEXT NOT NULL, trusted INTEGER NOT NULL DEFAULT 0, wrapped_key TEXT, sender_key TEXT,
			created_at INTEGER NOT NULL, seen_at INTEGER NOT NULL, PRIMARY KEY(user_id, device_id))`),
	]);
	schemaReady.add(db);
}

async function body(request) {
	const text = await request.text();
	if (text.length > MAX_BATCH * (MAX_PAYLOAD + 256)) throw new Error('size');
	return text ? JSON.parse(text) : {};
}

const text = (value, max) => String(value ?? '').trim().slice(0, max);

async function device(db, userId, deviceId) {
	if (!DEVICE.test(deviceId || '')) return null;
	return db.prepare('SELECT * FROM sync_devices WHERE user_id=? AND device_id=?').bind(userId, deviceId).first();
}

/**
 * @param {Request} request
 * @param {{DB: any}} env
 * @param {{userFromRequest: Function, publishAccountEvent?: Function}} helpers
 */
export async function handleHistorySync(request, env, helpers) {
	const url = new URL(request.url), path = url.pathname.replace(/\/+$/, ''), method = request.method, now = Date.now();
	const user = await helpers.userFromRequest(env.DB, request, true);
	if (!user) return fail('session_expired', '请先登录', 401);
	if (user.banned) return fail('account_banned', '账号暂时受限', 403);
	await ensureSchema(env.DB);
	const db = env.DB;
	// Other devices pull right away instead of on their next timer; a failed notice is harmless.
	const notify = async () => { try { await helpers.publishAccountEvent?.(env, user.id, { type: 'sync-changed' }); } catch { /* best effort */ } };
	let input = {};
	if (method !== 'GET' && method !== 'DELETE') {
		try { input = await body(request); } catch { return fail('invalid_request', '请求无效', 400); }
		if (!input || typeof input !== 'object' || Array.isArray(input)) return fail('invalid_request', '请求无效', 400);
	}
	const space = await db.prepare('SELECT * FROM sync_spaces WHERE user_id=?').bind(user.id).first();
	// Every call after setup names the calling device; only trusted devices touch records.
	const callerId = method === 'GET' || method === 'DELETE' ? url.searchParams.get('device') : input.device;
	const caller = await device(db, user.id, callerId);
	const trusted = !!caller?.trusted;
	if (caller) await db.prepare('UPDATE sync_devices SET seen_at=? WHERE user_id=? AND device_id=?').bind(now, user.id, caller.device_id).run();

	if (path === '/sync/status' && method === 'GET') {
		const devices = space ? (await db.prepare('SELECT device_id,name,platform,public_key,trusted,created_at,seen_at FROM sync_devices WHERE user_id=? ORDER BY created_at').bind(user.id).all()).results : [];
		return json({
			enabled: !!space, keyCheck: space?.key_check ?? null, seq: space?.seq ?? 0,
			bytes: space?.bytes ?? 0, limit: LIMIT_BYTES,
			device: caller ? { trusted, granted: !!caller.wrapped_key } : null,
			devices: devices.map(row => ({ ...row, trusted: !!row.trusted })),
		});
	}

	if (path === '/sync/setup' && method === 'POST') {
		if (space) return fail('sync_exists', '同步已开启，请在已同步的设备上确认此设备', 409);
		const check = text(input.keyCheck, 128), dev = text(input.device, 64), key = text(input.publicKey, 256);
		if (!B64.test(check) || !DEVICE.test(dev) || !B64.test(key)) return fail('invalid_request', '请求无效');
		await db.batch([
			db.prepare('INSERT INTO sync_spaces(user_id,key_check,created_at) VALUES(?,?,?)').bind(user.id, check, now),
			db.prepare('DELETE FROM sync_devices WHERE user_id=?').bind(user.id),
			db.prepare('INSERT INTO sync_devices(user_id,device_id,name,platform,public_key,trusted,created_at,seen_at) VALUES(?,?,?,?,?,1,?,?)')
				.bind(user.id, dev, text(input.name, 80) || 'Device', text(input.platform, 20) || 'unknown', key, now, now),
		]);
		return json({ ok: true });
	}

	if (!space) return fail('sync_disabled', '尚未开启同步', 404);

	if (path === '/sync/devices' && method === 'POST') {
		const dev = text(input.device, 64), key = text(input.publicKey, 256);
		if (!DEVICE.test(dev) || !B64.test(key)) return fail('invalid_request', '请求无效');
		const existing = await device(db, user.id, dev);
		if (existing) {
			// A device that changed its key must be confirmed again.
			if (existing.public_key !== key) await db.prepare('UPDATE sync_devices SET public_key=?,trusted=0,wrapped_key=NULL,sender_key=NULL,name=?,seen_at=? WHERE user_id=? AND device_id=?').bind(key, text(input.name, 80) || existing.name, now, user.id, dev).run();
			return json({ ok: true });
		}
		const count = await db.prepare('SELECT COUNT(*) AS total FROM sync_devices WHERE user_id=?').bind(user.id).first();
		if (Number(count?.total) >= MAX_DEVICES) return fail('device_limit', '同步设备过多，请先移除不用的设备');
		await db.prepare('INSERT INTO sync_devices(user_id,device_id,name,platform,public_key,trusted,created_at,seen_at) VALUES(?,?,?,?,?,0,?,?)')
			.bind(user.id, dev, text(input.name, 80) || 'Device', text(input.platform, 20) || 'unknown', key, now, now).run();
		await notify();
		return json({ ok: true });
	}

	if (path === '/sync/grants' && method === 'POST') {
		if (!trusted) return fail('device_untrusted', '此设备尚未加入同步', 403);
		const target = await device(db, user.id, text(input.target, 64));
		const wrapped = text(input.wrapped, 512), sender = text(input.senderKey, 256);
		if (!target || !B64.test(wrapped) || !B64.test(sender)) return fail('invalid_request', '请求无效');
		if (text(input.targetKey, 256) !== target.public_key) return fail('device_changed', '设备信息已变化，请重新确认', 409);
		await db.prepare('UPDATE sync_devices SET trusted=1,wrapped_key=?,sender_key=? WHERE user_id=? AND device_id=?').bind(wrapped, sender, user.id, target.device_id).run();
		await notify();
		return json({ ok: true });
	}

	if (path === '/sync/grant' && method === 'GET') {
		if (!caller?.wrapped_key) return fail('grant_pending', '等待已同步的设备确认', 404);
		return json({ wrapped: caller.wrapped_key, senderKey: caller.sender_key });
	}

	const removal = path.match(/^\/sync\/devices\/([A-Za-z0-9_-]{8,64})$/);
	if (removal && method === 'DELETE') {
		if (!trusted && removal[1] !== caller?.device_id) return fail('device_untrusted', '此设备尚未加入同步', 403);
		await db.prepare('DELETE FROM sync_devices WHERE user_id=? AND device_id=?').bind(user.id, removal[1]).run();
		return json({ ok: true });
	}

	if (path === '/sync/reset' && method === 'POST') {
		if (!trusted) return fail('device_untrusted', '此设备尚未加入同步', 403);
		await db.batch([
			db.prepare('DELETE FROM sync_records WHERE user_id=?').bind(user.id),
			db.prepare('DELETE FROM sync_devices WHERE user_id=?').bind(user.id),
			db.prepare('DELETE FROM sync_spaces WHERE user_id=?').bind(user.id),
		]);
		await notify();
		return json({ ok: true });
	}

	if (!trusted) return fail('device_untrusted', '此设备尚未加入同步', 403);

	if (path === '/sync/push' && method === 'POST') {
		const items = Array.isArray(input.items) ? input.items : null;
		if (!items || !items.length || items.length > MAX_BATCH) return fail('invalid_request', '请求无效');
		const ids = new Set();
		for (const item of items) {
			if (!item || !ID.test(item.id || '') || ids.has(item.id)) return fail('invalid_request', '记录无效');
			ids.add(item.id);
			if (!item.deleted && (typeof item.payload !== 'string' || !B64.test(item.payload) || item.payload.length > MAX_PAYLOAD)) return fail('invalid_request', '记录无效');
		}
		const previous = new Map();
		for (let start = 0; start < items.length; start += 50) {
			const slice = items.slice(start, start + 50);
			const rows = (await db.prepare(`SELECT id,size FROM sync_records WHERE user_id=? AND id IN (${slice.map(() => '?').join(',')})`).bind(user.id, ...slice.map(item => item.id)).all()).results;
			for (const row of rows) previous.set(row.id, Number(row.size));
		}
		const delta = items.reduce((sum, item) => sum + (item.deleted ? 0 : item.payload.length) - (previous.get(item.id) ?? 0), 0);
		if (space.bytes + delta > LIMIT_BYTES && delta > 0) return fail('sync_quota', '同步空间已满', 413);
		// One transaction: move the sequence, then number the records from it, so a reader never
		// sees a later number before an earlier one is written.
		const n = items.length;
		const results = await db.batch([
			db.prepare('UPDATE sync_spaces SET seq=seq+?,bytes=bytes+? WHERE user_id=?').bind(n, delta, user.id),
			...items.map((item, index) => db.prepare(`INSERT INTO sync_records(user_id,id,seq,deleted,payload,size,updated_at)
				VALUES(?,?,(SELECT seq FROM sync_spaces WHERE user_id=?)-?,?,?,?,?)
				ON CONFLICT(user_id,id) DO UPDATE SET seq=excluded.seq,deleted=excluded.deleted,payload=excluded.payload,size=excluded.size,updated_at=excluded.updated_at`)
				.bind(user.id, item.id, user.id, n - 1 - index, item.deleted ? 1 : 0, item.deleted ? null : item.payload, item.deleted ? 0 : item.payload.length, now)),
		]);
		if (!results[0]?.meta?.changes) return fail('sync_disabled', '尚未开启同步', 404);
		const seq = (await db.prepare('SELECT seq FROM sync_spaces WHERE user_id=?').bind(user.id).first())?.seq ?? 0;
		await notify();
		return json({ ok: true, seq });
	}

	if (path === '/sync/pull' && method === 'GET') {
		const since = Math.max(0, Number.parseInt(url.searchParams.get('since') || '0', 10) || 0);
		const rows = (await db.prepare('SELECT id,seq,deleted,payload FROM sync_records WHERE user_id=? AND seq>? ORDER BY seq LIMIT ?').bind(user.id, since, PULL_LIMIT + 1).all()).results;
		const more = rows.length > PULL_LIMIT;
		const items = rows.slice(0, PULL_LIMIT).map(row => ({ id: row.id, seq: row.seq, deleted: !!row.deleted, ...(row.deleted ? {} : { payload: row.payload }) }));
		return json({ items, seq: items.at(-1)?.seq ?? since, latest: space.seq, more });
	}

	return fail('not_found', 'Not Found', 404);
}
