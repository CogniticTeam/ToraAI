// Desktop chat-history sync against the real server layer (in-memory SQLite). A second "phone"
// client is played with the shared crypto module, the way the iOS app formats records.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test, { after } from 'node:test';

const home = mkdtempSync(join(tmpdir(), 'tora-history-sync-test-'));
process.env.TORA_HOME = home;
after(() => rmSync(home, { recursive: true, force: true }));

const crypto = await import('../src/asapi/history-sync-crypto.js');
const sync = await import('../src/asapi/history-sync.js');
const store = await import('../src/asapi/store.js');
const { handleHistorySync } = await import('../../auth-worker/regional-layers/history-sync/tora-history-sync.mjs');

function server() {
	const sqlite = new DatabaseSync(':memory:');
	sqlite.exec('CREATE TABLE users(id INTEGER PRIMARY KEY, banned INTEGER); INSERT INTO users VALUES(1,0);');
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
		batch: async statements => { sqlite.exec('BEGIN'); try { const out = []; for (const s of statements) out.push(await s.run()); sqlite.exec('COMMIT'); return out; } catch (e) { sqlite.exec('ROLLBACK'); throw e; } },
	};
	const helpers = { userFromRequest: async () => ({ id: 1, banned: 0 }) };
	return (path, init = {}) => handleHistorySync(new Request('https://api.example.invalid' + path, init), { DB }, helpers);
}

const fetchServer = server();
const started = [];
sync.configureHistorySync({ account: fetchServer, isRunning: () => false, startRun: run => started.push(run) });

// The phone: its own device key, the same record format.
const phone = { device: 'phone-device-0001', ...(await crypto.newDeviceKeys()) };
const call = async (path, body, method = body ? 'POST' : 'GET') => {
	const response = await fetchServer(path, { method, headers: { 'content-type': 'application/json' }, ...(body ? { body: JSON.stringify(body) } : {}) });
	return response.json();
};

test('crypto round trip and pairing code are stable', async () => {
	const key = crypto.newSyncKey();
	const keys = await crypto.deriveKeys(key);
	const id = await keys.recordId('m:conv:msg');
	assert.equal(id.length, 43);
	assert.deepEqual(await keys.open(await keys.seal({ hello: '世界' }, id), id), { hello: '世界' });
	await assert.rejects(keys.open(await keys.seal({ a: 1 }, id), 'other-id'));
	const mac = await crypto.newDeviceKeys();
	const wrapped = await crypto.wrapSyncKey(key, { privateKey: mac.privateKey, targetPublicKey: phone.publicKey, targetDevice: phone.device });
	const unwrapped = await crypto.unwrapSyncKey(wrapped, { privateKey: phone.privateKey, senderPublicKey: mac.publicKey, device: phone.device });
	assert.deepEqual([...unwrapped], [...key]);
	assert.match(await crypto.pairingCode(phone.publicKey), /^\d{6}$/);
});

test('desktop and phone exchange conversations end to end', async () => {
	// A desktop task with a tool reply.
	const agent = store.listAgents()[0]?.id ?? store.createAgent?.({ name: 'Covey' })?.id;
	const task = store.createSessionRecord({ agent_id: agent, coveyCfg: {}, cwd: null });
	task.config.name = '修复登录页';
	task.display = [
		{ id: 'u1', role: 'user', name: 'user', content: [{ type: 'text', text: '修一下按钮颜色' }], created_at: '2026-12-12T10:00:00.000Z', finished_at: '2026-12-12T10:00:00.000Z' },
		{ id: 'a1', role: 'assistant', name: 'assistant', content: [
			{ type: 'tool_call', id: 't1', name: 'Edit', input: '{}' }, { type: 'tool_call', id: 't2', name: 'Edit', input: '{}' },
			{ type: 'text', text: '已调整对比度。' },
		], created_at: '2026-12-12T10:00:01.000Z', finished_at: '2026-12-12T10:00:09.000Z' },
	];
	store.saveSessionRecord(task);

	const status = await sync.enableHistorySync();
	assert.equal(status.enabled, true);
	assert.equal(status.joined, true);
	await sync.syncHistoryNow();

	// The phone registers, the Mac approves it after comparing codes, the phone unwraps the key.
	await call('/sync/devices', { device: phone.device, publicKey: phone.publicKey, name: 'iPhone', platform: 'ios' });
	const pending = (await sync.historySyncStatus()).devices.find(device => device.id === phone.device);
	assert.equal(pending.code, await crypto.pairingCode(phone.publicKey));
	await sync.approveHistorySyncDevice(phone.device);
	const grant = await call(`/sync/grant?device=${phone.device}`);
	const key = await crypto.unwrapSyncKey(grant.wrapped, { privateKey: phone.privateKey, senderPublicKey: grant.senderKey, device: phone.device });
	const keys = await crypto.deriveKeys(key);
	assert.equal(keys.keyCheck, (await call(`/sync/status?device=${phone.device}`)).keyCheck);

	// The phone sees the task, its messages and a tool summary — never the tool inputs.
	const pulled = await call(`/sync/pull?device=${phone.device}&since=0`);
	const values = await Promise.all(pulled.items.filter(item => !item.deleted).map(item => keys.open(item.payload, item.id)));
	const header = values.find(value => value.t === 'c' && value.id === task.id);
	assert.equal(header.kind, 'task');
	assert.equal(header.title, '修复登录页');
	const reply = values.find(value => value.t === 'm' && value.id === 'a1');
	assert.equal(reply.text, '已调整对比度。');
	assert.equal(reply.tools, 'Edit ×2');

	// The phone adds a chat of its own and asks the Mac to continue the task.
	const seal = async (recordKey, value) => { const id = await keys.recordId(recordKey); return { id, payload: await keys.seal(value, id) }; };
	await call('/sync/push', { device: phone.device, items: [
		await seal('c:phone-chat-1', { t: 'c', id: 'phone-chat-1', title: '周末去哪', origin: 'ios', kind: 'chat', createdAt: '2026-12-12T11:00:00.000Z', updatedAt: '2026-12-12T11:00:00.000Z' }),
		await seal('m:phone-chat-1:p1', { t: 'm', conv: 'phone-chat-1', id: 'p1', role: 'user', text: '推荐个公园', createdAt: '2026-12-12T11:00:00.000Z', updatedAt: '2026-12-12T11:00:00.000Z', from: 'ios' }),
		await seal('m:phone-chat-1:p2', { t: 'm', conv: 'phone-chat-1', id: 'p2', role: 'assistant', text: '去植物园。', createdAt: '2026-12-12T11:00:02.000Z', updatedAt: '2026-12-12T11:00:02.000Z', from: 'ios' }),
		await seal(`m:${task.id}:r1`, { t: 'm', conv: task.id, id: 'r1', role: 'user', text: '再把字号调大', run: true, createdAt: '2026-12-12T11:05:00.000Z', updatedAt: '2026-12-12T11:05:00.000Z', from: 'ios' }),
	] });
	await sync.syncHistoryNow();

	const imported = store.listSessionRecords().find(record => record.origin?.type === 'synced');
	assert.equal(imported.config.name, '周末去哪');
	assert.deepEqual(imported.display.map(message => [message.role, message.content[0].text]), [['user', '推荐个公园'], ['assistant', '去植物园。']]);
	assert.deepEqual(imported.internal.map(message => message.role), ['user', 'assistant']);
	assert.deepEqual(started, [{ sessionId: task.id, text: '再把字号调大' }]);

	// Nothing echoes back on the next round.
	const before = (await call(`/sync/status?device=${phone.device}`)).seq;
	await sync.syncHistoryNow();
	assert.equal((await call(`/sync/status?device=${phone.device}`)).seq, before);

	// The phone deletes a message; the Mac drops it.
	await call('/sync/push', { device: phone.device, items: [{ id: await keys.recordId('m:phone-chat-1:p2'), deleted: true }] });
	await sync.syncHistoryNow();
	assert.deepEqual(store.loadSessionRecord(imported.id).display.map(message => message.id), ['p1']);

	// Deleting the task on the Mac sends tombstones for it.
	store.deleteSession(task.id);
	await sync.syncHistoryNow();
	const after = await call(`/sync/pull?device=${phone.device}&since=${before}`);
	const deleted = new Set(after.items.filter(item => item.deleted).map(item => item.id));
	assert.ok(deleted.has(await keys.recordId(`c:${task.id}`)));
	assert.ok(deleted.has(await keys.recordId(`m:${task.id}:a1`)));

	await sync.disableHistorySync({ erase: true });
	assert.equal((await call(`/sync/status?device=${phone.device}`)).enabled, false);
});
