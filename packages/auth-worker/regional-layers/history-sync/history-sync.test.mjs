// node --test regional-layers/history-sync/history-sync.test.mjs
// Drives the layer with an in-memory SQLite D1 stand-in: setup, pairing, push/pull, tombstones,
// quota, untrusted devices and account isolation.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { handleHistorySync, isHistorySyncPath } from './tora-history-sync.mjs';

function setup() {
	const sqlite = new DatabaseSync(':memory:');
	sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY, banned INTEGER); INSERT INTO users VALUES(1,0),(2,0),(3,1);');
	const DB = {
		prepare(sql) {
			const statement = args => ({
				bind: (...values) => statement(values),
				first: async () => sqlite.prepare(sql).get(...args) || null,
				all: async () => ({ results: sqlite.prepare(sql).all(...args) }),
				run: async () => ({ meta: { changes: sqlite.prepare(sql).run(...args).changes } }),
			});
			return statement([]);
		},
		batch: async statements => {
			sqlite.exec('BEGIN');
			try { const out = []; for (const s of statements) out.push(await s.run()); sqlite.exec('COMMIT'); return out; }
			catch (error) { sqlite.exec('ROLLBACK'); throw error; }
		},
	};
	const events = [];
	const helpers = {
		userFromRequest: async (_db, request) => {
			const id = Number((request.headers.get('authorization') || '').replace('Bearer user-', ''));
			return sqlite.prepare('SELECT * FROM users WHERE id=?').get(id) || null;
		},
		publishAccountEvent: async (_env, userId, event) => { events.push([userId, event.type]); },
	};
	const call = async (user, method, path, body) => {
		const response = await handleHistorySync(new Request('https://api.example.invalid' + path, {
			method, headers: { authorization: user ? `Bearer user-${user}` : '', 'content-type': 'application/json' },
			...(body ? { body: JSON.stringify(body) } : {}),
		}), { DB }, helpers);
		return { status: response.status, body: await response.json() };
	};
	return { call, events };
}

const id = n => `record-${String(n).padStart(12, '0')}`;

test('routes only /sync', () => {
	assert.equal(isHistorySyncPath('/sync/push'), true);
	assert.equal(isHistorySyncPath('/syncing'), false);
});

test('setup, pairing, push and pull', async () => {
	const { call, events } = setup();
	assert.equal((await call(null, 'GET', '/sync/status')).status, 401);
	assert.equal((await call(3, 'GET', '/sync/status')).status, 403);
	assert.equal((await call(1, 'GET', '/sync/status?device=mac-device-1')).body.enabled, false);
	assert.equal((await call(1, 'POST', '/sync/push', { device: 'mac-device-1', items: [] })).status, 404);

	assert.equal((await call(1, 'POST', '/sync/setup', { device: 'mac-device-1', publicKey: 'PUBMAC', keyCheck: 'CHECK', name: 'Mac', platform: 'macos' })).status, 200);
	assert.equal((await call(1, 'POST', '/sync/setup', { device: 'ios-device-1', publicKey: 'PUBIOS', keyCheck: 'OTHER' })).status, 409);

	// A new device registers and cannot touch records until a trusted device grants the key.
	assert.equal((await call(1, 'POST', '/sync/devices', { device: 'ios-device-1', publicKey: 'PUBIOS', name: 'iPhone', platform: 'ios' })).status, 200);
	assert.equal((await call(1, 'GET', '/sync/pull?device=ios-device-1')).status, 403);
	assert.equal((await call(1, 'GET', '/sync/grant?device=ios-device-1')).status, 404);
	assert.equal((await call(1, 'POST', '/sync/grants', { device: 'ios-device-1', target: 'ios-device-1', targetKey: 'PUBIOS', wrapped: 'W', senderKey: 'S' })).status, 403);
	assert.equal((await call(1, 'POST', '/sync/grants', { device: 'mac-device-1', target: 'ios-device-1', targetKey: 'STALE', wrapped: 'W', senderKey: 'S' })).status, 409);
	assert.equal((await call(1, 'POST', '/sync/grants', { device: 'mac-device-1', target: 'ios-device-1', targetKey: 'PUBIOS', wrapped: 'WRAPPED', senderKey: 'PUBMAC' })).status, 200);
	assert.deepEqual((await call(1, 'GET', '/sync/grant?device=ios-device-1')).body, { wrapped: 'WRAPPED', senderKey: 'PUBMAC' });
	const status = (await call(1, 'GET', '/sync/status?device=ios-device-1')).body;
	assert.equal(status.keyCheck, 'CHECK');
	assert.deepEqual(status.device, { trusted: true, granted: true });
	assert.equal(status.devices.length, 2);

	const pushed = await call(1, 'POST', '/sync/push', { device: 'mac-device-1', items: [{ id: id(1), payload: 'AAAA' }, { id: id(2), payload: 'BBBB' }] });
	assert.equal(pushed.status, 200);
	assert.equal(pushed.body.seq, 2);
	await call(1, 'POST', '/sync/push', { device: 'ios-device-1', items: [{ id: id(1), deleted: true }, { id: id(3), payload: 'CCCC' }] });
	const all = (await call(1, 'GET', '/sync/pull?device=ios-device-1&since=0')).body;
	assert.deepEqual(all.items.map(item => [item.id, item.seq, item.deleted]), [[id(2), 2, false], [id(1), 3, true], [id(3), 4, false]]);
	assert.equal(all.items[0].payload, 'BBBB');
	assert.equal('payload' in all.items[1], false);
	const later = (await call(1, 'GET', '/sync/pull?device=mac-device-1&since=3')).body;
	assert.deepEqual(later.items.map(item => item.id), [id(3)]);
	assert.equal((await call(1, 'GET', '/sync/status?device=mac-device-1')).body.bytes, 8);
	assert.ok(events.some(([user, type]) => user === 1 && type === 'sync-changed'));

	// Another account sees none of it.
	assert.equal((await call(2, 'GET', '/sync/status?device=mac-device-1')).body.enabled, false);

	// A device whose key changes must be confirmed again.
	await call(1, 'POST', '/sync/devices', { device: 'ios-device-1', publicKey: 'NEWKEY' });
	assert.equal((await call(1, 'GET', '/sync/pull?device=ios-device-1')).status, 403);

	assert.equal((await call(1, 'POST', '/sync/reset', { device: 'mac-device-1' })).status, 200);
	assert.equal((await call(1, 'GET', '/sync/status?device=mac-device-1')).body.enabled, false);
});

test('rejects bad records and enforces the quota', async () => {
	const { call } = setup();
	await call(1, 'POST', '/sync/setup', { device: 'mac-device-1', publicKey: 'PUB', keyCheck: 'CHECK' });
	const push = items => call(1, 'POST', '/sync/push', { device: 'mac-device-1', items });
	assert.equal((await push([{ id: 'short', payload: 'A' }])).status, 400);
	assert.equal((await push([{ id: id(1), payload: 'not base64!' }])).status, 400);
	assert.equal((await push([{ id: id(1), payload: 'A' }, { id: id(1), payload: 'B' }])).status, 400);
	assert.equal((await push([{ id: id(1), payload: 'A'.repeat(256 * 1024 + 1) }])).status, 400);
	const big = 'A'.repeat(200 * 1024);
	let n = 0, status = 200;
	while (status === 200 && n < 1100) {
		status = (await push(Array.from({ length: 10 }, () => ({ id: id(++n), payload: big })))).status;
	}
	assert.equal(status, 413);
	// Replacing records with smaller ones still works when the space is full.
	assert.equal((await push([{ id: id(1), payload: 'A' }])).status, 200);
});
