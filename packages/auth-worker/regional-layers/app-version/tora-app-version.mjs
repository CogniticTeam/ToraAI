// Covey app version policy for the regional API: lets the server require an app update.
//
//   GET /mobile/app-version?platform=ios        public, no sign-in (the update screen must work
//                                               signed out). The path sits under /mobile/ so the
//                                               China proxies forward it unchanged.
//   GET /admin/app-version                      every platform's policy (after the admin key check)
//   PUT /admin/app-version                      { platform, minimumVersion, requireLatest, latestVersion, message }
//
// The answer: { platform, minimumVersion, requireLatest, latestVersion, message, updatedAt }.
//   minimumVersion  installed versions below it must update (null: no minimum)
//   requireLatest   the app must match the newest release. iOS looks the App Store version up
//                   itself (iTunes lookup); desktop has no store, so it compares with latestVersion
//   latestVersion   desktop only: the version on the website. Raise it when a release is published
//   message         optional text shown on the update screen (null: the app's own text)
// With no row saved, both default to requireLatest: true (asked for on 2026-12-12 and 12-13);
// desktop blocks nothing until latestVersion or minimumVersion is set.
//
// Self-contained (no imports): copied next to the live bundle and wired in by patch.mjs.

const PLATFORMS = ['ios', 'desktop'];
const DEFAULTS = {
	ios: { minimumVersion: null, requireLatest: true, latestVersion: null, message: null },
	desktop: { minimumVersion: null, requireLatest: true, latestVersion: null, message: null },
};
const VERSION = /^\d{1,4}(?:\.\d{1,4}){0,3}$/;
const MAX_MESSAGE = 500;

const json = (body, status = 200, cache = 'no-store') => new Response(JSON.stringify(body), {
	status, headers: { 'content-type': 'application/json; charset=utf-8', 'access-control-allow-origin': '*', 'cache-control': cache },
});
const fail = (code, detail, status = 400) => json({ code, detail }, status);

export const isAppVersionPath = path => path === '/mobile/app-version';
export const isAdminAppVersionPath = path => path === '/admin/app-version';

const schemaReady = new WeakSet();
async function ensureSchema(db) {
	if (schemaReady.has(db)) return;
	await db.prepare(`CREATE TABLE IF NOT EXISTS app_version_policy(
		platform TEXT PRIMARY KEY, minimum_version TEXT, require_latest INTEGER NOT NULL DEFAULT 0,
		message TEXT, updated_at INTEGER NOT NULL)`).run();
	// Added for desktop after the first (iOS-only) deploy.
	const columns = (await db.prepare('PRAGMA table_info(app_version_policy)').all()).results || [];
	if (!columns.some(column => column.name === 'latest_version')) {
		await db.prepare('ALTER TABLE app_version_policy ADD COLUMN latest_version TEXT').run();
	}
	schemaReady.add(db);
}

async function policy(db, platform) {
	const row = await db.prepare('SELECT * FROM app_version_policy WHERE platform=?').bind(platform).first();
	if (!row) return { platform, ...DEFAULTS[platform], updatedAt: null };
	return {
		platform,
		minimumVersion: row.minimum_version || null,
		requireLatest: !!row.require_latest,
		latestVersion: row.latest_version || null,
		message: row.message || null,
		updatedAt: row.updated_at,
	};
}

export async function handleAppVersion(request, env) {
	if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: { 'access-control-allow-origin': '*', 'access-control-allow-methods': 'GET', 'access-control-max-age': '86400' } });
	if (request.method !== 'GET') return fail('method_not_allowed', 'Method Not Allowed', 405);
	const platform = new URL(request.url).searchParams.get('platform') || 'ios';
	if (!PLATFORMS.includes(platform)) return fail('unknown_platform', 'Unknown platform', 404);
	await ensureSchema(env.DB);
	// A short cache keeps launch fast; a raised minimum reaches everyone within a minute.
	return json(await policy(env.DB, platform), 200, 'public, max-age=60');
}

// Call only after the caller has passed the admin key check.
export async function handleAdminAppVersion(request, env) {
	await ensureSchema(env.DB);
	if (request.method === 'GET') {
		return json({ policies: await Promise.all(PLATFORMS.map(p => policy(env.DB, p))) });
	}
	if (request.method !== 'PUT') return fail('method_not_allowed', 'Method Not Allowed', 405);
	let body;
	try { body = JSON.parse(await request.text() || '{}'); } catch { return fail('invalid_json', 'Invalid JSON'); }
	const platform = body.platform || 'ios';
	if (!PLATFORMS.includes(platform)) return fail('unknown_platform', 'Unknown platform');
	const current = await policy(env.DB, platform);
	const minimumVersion = body.minimumVersion === undefined ? current.minimumVersion : body.minimumVersion;
	if (minimumVersion !== null && (typeof minimumVersion !== 'string' || !VERSION.test(minimumVersion))) {
		return fail('invalid_version', 'minimumVersion must look like 1.2 or 1.2.3, or be null');
	}
	const latestVersion = body.latestVersion === undefined ? current.latestVersion : body.latestVersion;
	if (latestVersion !== null && (typeof latestVersion !== 'string' || !VERSION.test(latestVersion))) {
		return fail('invalid_version', 'latestVersion must look like 1.2 or 1.2.3, or be null');
	}
	const requireLatest = body.requireLatest === undefined ? current.requireLatest : body.requireLatest;
	if (typeof requireLatest !== 'boolean') return fail('invalid_require_latest', 'requireLatest must be true or false');
	const rawMessage = body.message === undefined ? current.message : body.message;
	if (rawMessage !== null && typeof rawMessage !== 'string') return fail('invalid_message', 'message must be text or null');
	const message = rawMessage?.trim() ? rawMessage.trim() : null;
	if (message && message.length > MAX_MESSAGE) return fail('invalid_message', `message is limited to ${MAX_MESSAGE} characters`);
	await env.DB.prepare(`INSERT INTO app_version_policy(platform,minimum_version,require_latest,latest_version,message,updated_at) VALUES(?,?,?,?,?,?)
		ON CONFLICT(platform) DO UPDATE SET minimum_version=excluded.minimum_version, require_latest=excluded.require_latest,
		latest_version=excluded.latest_version, message=excluded.message, updated_at=excluded.updated_at`)
		.bind(platform, minimumVersion, requireLatest ? 1 : 0, latestVersion, message, Date.now()).run();
	return json(await policy(env.DB, platform));
}
