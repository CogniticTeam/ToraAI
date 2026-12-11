import { readFile, mkdir } from 'node:fs/promises';
import { resolve, join } from 'node:path';
import { isIP } from 'node:net';
import { Miniflare } from 'miniflare';
import maxmind from 'maxmind';
import { verifyAttestation } from 'node-app-attest';
import { createApnsSender } from './apns.mjs';

const origins = new Map([
  ['china', 'https://api.cogniticteam.com.cn'],
  ['global', 'https://api-global.cogniticteam.com'],
]);

async function verifyMobileApp(request) {
  if (request.method !== 'POST' || request.url !== 'https://app-attest.internal/verify') return new Response(null, { status: 404 });
  try {
    const { keyId, challenge, attestation } = await request.json();
    await verifyAttestation({
      keyId, challenge, attestation: Buffer.from(attestation, 'base64'),
      bundleIdentifier: 'com.cogniticteam.tora', teamIdentifier: 'WR54859WSF',
      allowDevelopmentEnvironment: false,
    });
    return new Response(null, { status: 204 });
  } catch { return new Response(null, { status: 403 }); }
}

// Apple's endpoints accept Node's HTTPS client, while this workerd runtime receives 403.
async function fetchAppleAuth(request) {
  const url = new URL(request.url);
  const isKeys = request.method === 'GET' && url.pathname === '/auth/keys';
  const isExchange = request.method === 'POST' && ['/auth/token', '/auth/revoke'].includes(url.pathname);
  if (url.origin !== 'https://appleid.apple.com' || url.username || url.password ||
      url.search || url.hash || (!isKeys && !isExchange)) {
    return new Response(null, { status: 400 });
  }

  try {
    const body = isExchange ? await request.text() : undefined;
    if (body && Buffer.byteLength(body) > 16384) return new Response(null, { status: 413 });
    const headers = { accept: 'application/json' };
    if (isExchange) headers['content-type'] = 'application/x-www-form-urlencoded';
    const response = await fetch(url, {
      method: request.method, headers, body, redirect: 'manual', signal: AbortSignal.timeout(10000),
    });
    return new Response(response.body, {
      status: response.status, headers: { 'content-type': response.headers.get('content-type') || 'application/octet-stream' },
    });
  } catch {
    return new Response(null, { status: 502 });
  }
}

async function start() {
  const edition = process.env.TORA_EDITION;
  const origin = origins.get(edition);
  if (!origin || !process.env.TORA_DATA_DIR || !process.env.TORA_BINDINGS_FILE) {
    throw new Error('TORA_EDITION, TORA_DATA_DIR and TORA_BINDINGS_FILE are required.');
  }
  const port = Number(process.env.TORA_SERVICE_PORT || 8787);
  if (!Number.isInteger(port) || port < 1024 || port > 65535) throw new Error('Invalid service port.');

  const bundle = resolve(process.env.TORA_WORKER_BUNDLE || 'bundle');
  const entry = join(bundle, 'index.js');
  await readFile(entry);
  const state = resolve(process.env.TORA_DATA_DIR, edition);
  await mkdir(state, { recursive: true, mode: 0o700 });
  const countryDatabase = await maxmind.open(resolve(process.env.TORA_DATA_DIR, 'geo', 'country.mmdb'))
    .catch(() => { console.warn('IP country database unavailable.'); return null; });

  function lookupCountry(request) {
    const ip = new URL(request.url).searchParams.get('ip') || '';
    const country = isIP(ip) ? countryDatabase?.get(ip)?.country?.iso_code : null;
    return Response.json({ country: country ?? null });
  }

  const bindings = JSON.parse(await readFile(process.env.TORA_BINDINGS_FILE, 'utf8'));
  if (!bindings || Array.isArray(bindings) || typeof bindings !== 'object' ||
      Object.entries(bindings).some(([key, value]) => !/^[A-Z][A-Z0-9_]*$/.test(key) || typeof value !== 'string')) {
    throw new Error('Bindings must be an object of strings with a regional admin token.');
  }
  const validAdminCredential = 'ADMIN_TOKEN_SHA256' in bindings
    ? /^[a-f0-9]{64}$/.test(bindings.ADMIN_TOKEN_SHA256)
    : typeof bindings.ADMIN_TOKEN === 'string' && bindings.ADMIN_TOKEN.length >= 32;
  if (!validAdminCredential) throw new Error('Regional admin credential is invalid.');
  if (bindings.TURNSTILE_DEV_BYPASS || 'DB' in bindings || 'ACCOUNT_EVENTS' in bindings ||
      'APPLE_AUTH_HTTP' in bindings || 'IP_COUNTRY' in bindings || 'MOBILE_APP_ATTEST' in bindings || 'APNS' in bindings) {
    throw new Error('Reserved binding or test verification configuration.');
  }

  // Push notifications are optional: without a key the API runs as before and skips pushes.
  const apns = process.env.TORA_APNS_KEY_FILE && process.env.TORA_APNS_KEY_ID
    ? await createApnsSender({
      keyFile: process.env.TORA_APNS_KEY_FILE, keyId: process.env.TORA_APNS_KEY_ID,
      teamId: 'WR54859WSF', topic: 'com.cogniticteam.tora',
    })
    : null;
  if (!apns) console.warn('APNs key not configured; push notifications are off.');

  const filename = new URL(origin).hostname;
  const worker = new Miniflare({
    host: '127.0.0.1',
    port,
    compatibilityDate: '2024-09-23',
    compatibilityFlags: ['nodejs_compat', 'enable_nodejs_http_modules'],
    modules: true,
    modulesRoot: bundle,
    modulesRules: [
      { type: 'ESModule', include: ['**/*.js', '**/*.mjs'] },
      { type: 'Text', include: ['**/*.html', '**/*.sql'] },
    ],
    scriptPath: entry,
    bindings: { ...bindings, TORA_EDITION: edition, PASSKEY_ORIGIN: origin, PASSKEY_RP_ID: filename, ADMIN_TRUST_FORWARDED_IP: '1' },
    serviceBindings: {
      APPLE_AUTH_HTTP: fetchAppleAuth, IP_COUNTRY: lookupCountry, MOBILE_APP_ATTEST: verifyMobileApp,
      ...(apns ? { APNS: apns.handle } : {}),
    },
    d1Databases: { DB: 'tora-' + edition },
    d1Persist: join(state, 'database'),
    durableObjects: { ACCOUNT_EVENTS: { className: 'AccountEvents', useSQLite: true } },
    durableObjectsPersist: join(state, 'events'),
    liveReload: false,
  });

  let schedule = null;
  const stop = async () => { clearInterval(schedule); apns?.close(); await worker.dispose(); };
  process.once('SIGTERM', stop);
  process.once('SIGINT', stop);
  try {
    await worker.ready;
    const response = await worker.dispatchFetch(origin + '/health');
    if (!(response.ok && (await response.json()).edition === edition)) throw new Error('Edition health check failed.');
    console.log('Covey ' + edition + ' ready at 127.0.0.1:' + port);
    // Time-based work (scheduled pushes) runs through the Worker's scheduled handler.
    let running = false;
    schedule = setInterval(async () => {
      if (running) return;
      running = true;
      try { await (await worker.getWorker()).scheduled({ scheduledTime: new Date(), cron: '*/5 * * * *' }); }
      catch { console.warn('Scheduled run failed.'); }
      finally { running = false; }
    }, 5 * 60 * 1000);
  } catch (error) {
    await stop();
    throw error;
  }
}

start().catch(error => {
  console.error('Covey service failed:', error instanceof Error ? error.message : 'unknown error');
  process.exitCode = 1;
});
