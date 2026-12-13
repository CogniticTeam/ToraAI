// node --test regional-layers/app-version/app-version.test.mjs
// Drives the layer with an in-memory SQLite D1 stand-in, and checks patch.mjs against local src.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { handleAppVersion, handleAdminAppVersion, isAppVersionPath } from './tora-app-version.mjs';

const here = dirname(fileURLToPath(import.meta.url));

function database() {
	const sqlite = new DatabaseSync(':memory:');
	return {
		prepare(sql) {
			const statement = args => ({
				bind: (...values) => statement(values),
				first: async () => sqlite.prepare(sql).get(...args) || null,
				all: async () => ({ results: sqlite.prepare(sql).all(...args) }),
				run: async () => ({ meta: { changes: sqlite.prepare(sql).run(...args).changes } }),
			});
			return statement([]);
		},
	};
}

const call = async (handler, env, method, path, body) => {
	const response = await handler(new Request('https://api.example.invalid' + path, {
		method, ...(body ? { body: JSON.stringify(body) } : {}),
	}), env);
	return { status: response.status, cache: response.headers.get('cache-control'), body: await response.json() };
};

test('defaults to requiring the App Store version', async () => {
	const env = { DB: database() };
	const result = await call(handleAppVersion, env, 'GET', '/mobile/app-version?platform=ios');
	assert.equal(result.status, 200);
	assert.equal(result.cache, 'public, max-age=60');
	assert.deepEqual(result.body, { platform: 'ios', minimumVersion: null, requireLatest: true, latestVersion: null, message: null, updatedAt: null });
	assert.equal((await call(handleAppVersion, env, 'GET', '/mobile/app-version?platform=android')).status, 404);
	assert.equal((await call(handleAppVersion, env, 'GET', '/mobile/app-version?platform=desktop')).body.latestVersion, null);
	assert.equal((await call(handleAppVersion, env, 'POST', '/mobile/app-version')).status, 405);
	assert.ok(isAppVersionPath('/mobile/app-version'));
	assert.ok(!isAppVersionPath('/mobile/app-version/x'));
});

test('admin sets, keeps and validates the policy', async () => {
	const env = { DB: database() };
	let saved = await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', { platform: 'ios', minimumVersion: '1.2', requireLatest: false });
	assert.equal(saved.status, 200);
	assert.equal(saved.body.minimumVersion, '1.2');
	assert.equal(saved.body.requireLatest, false);
	// Fields left out keep their saved value.
	saved = await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', { message: '  请更新到最新版本  ' });
	assert.deepEqual([saved.body.minimumVersion, saved.body.requireLatest, saved.body.message], ['1.2', false, '请更新到最新版本']);
	const pub = await call(handleAppVersion, env, 'GET', '/mobile/app-version');
	assert.equal(pub.body.minimumVersion, '1.2');
	assert.ok(pub.body.updatedAt > 0);
	saved = await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', { minimumVersion: null, requireLatest: true, message: null });
	assert.deepEqual([saved.body.minimumVersion, saved.body.requireLatest, saved.body.message], [null, true, null]);
	for (const bad of [{ minimumVersion: 'v1.2' }, { minimumVersion: 12 }, { requireLatest: 'yes' }, { platform: 'android' }, { message: 'x'.repeat(501) }]) {
		assert.equal((await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', bad)).status, 400, JSON.stringify(bad));
	}
	const all = await call(handleAdminAppVersion, env, 'GET', '/admin/app-version');
	assert.equal(all.body.policies.length, 2);
	assert.equal((await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', { platform: 'desktop', latestVersion: 'x' })).status, 400);
	const desktop = await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', { platform: 'desktop', latestVersion: '1.1.4' });
	assert.deepEqual([desktop.body.platform, desktop.body.latestVersion, desktop.body.requireLatest], ['desktop', '1.1.4', true]);
	assert.equal((await call(handleAppVersion, env, 'GET', '/mobile/app-version?platform=desktop')).body.latestVersion, '1.1.4');
	assert.equal((await call(handleAppVersion, env, 'GET', '/mobile/app-version?platform=ios')).body.latestVersion, null);
});

test('adds latest_version to a table created by the first deploy', async () => {
	const DB = database();
	await DB.prepare('CREATE TABLE app_version_policy(platform TEXT PRIMARY KEY, minimum_version TEXT, require_latest INTEGER NOT NULL DEFAULT 0, message TEXT, updated_at INTEGER NOT NULL)').run();
	await DB.prepare("INSERT INTO app_version_policy VALUES('ios','1.1',1,NULL,1)").run();
	const env = { DB };
	const ios = await call(handleAppVersion, env, 'GET', '/mobile/app-version?platform=ios');
	assert.deepEqual([ios.body.minimumVersion, ios.body.latestVersion], ['1.1', null]);
	const saved = await call(handleAdminAppVersion, env, 'PUT', '/admin/app-version', { platform: 'desktop', latestVersion: '1.1.3' });
	assert.equal(saved.body.latestVersion, '1.1.3');
});

test('patch.mjs wires both routes into the router', () => {
	const dir = mkdtempSync(join(tmpdir(), 'app-version-'));
	const target = join(dir, 'index.js');
	copyFileSync(join(here, '../../src/index.js'), target);
	execFileSync(process.execPath, [join(here, 'patch.mjs'), target]);
	const patched = readFileSync(target, 'utf8');
	const publicRoute = patched.indexOf('if (isAppVersionPath(p)) return handleAppVersion(request, env);');
	const mobile = patched.indexOf("if(p.startsWith('/mobile/'))return handleMobilePlatform");
	const adminCheck = patched.indexOf("if (p.startsWith('/admin/')) {");
	const adminRoute = patched.indexOf('if (isAdminAppVersionPath(p)) return handleAdminAppVersion(request, env);');
	const keyCheck = patched.indexOf("bad('管理密钥无效', 401)", adminCheck);
	assert.ok(publicRoute > 0 && publicRoute < mobile);
	assert.ok(keyCheck > adminCheck && adminRoute > keyCheck);
	assert.throws(() => execFileSync(process.execPath, [join(here, 'patch.mjs'), target], { stdio: 'pipe' }));
});
