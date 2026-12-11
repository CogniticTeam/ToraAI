import { connect, constants } from 'node:http2';
import { createPrivateKey, createSign } from 'node:crypto';
import { readFile } from 'node:fs/promises';

// APNs needs HTTP/2 and a token signed with the .p8 key, so delivery runs here in Node and the
// Worker reaches it through the APNS service binding. The key never enters the Worker.
const hosts = { production: 'https://api.push.apple.com', development: 'https://api.sandbox.push.apple.com' };
const deviceToken = /^[0-9a-f]{64,200}$/;
const MAX_PER_REQUEST = 500;
const CONCURRENCY = 20;

const base64url = value => Buffer.from(value).toString('base64url');

export async function createApnsSender({ keyFile, keyId, teamId, topic }) {
  if (!/^[A-Z0-9]{10}$/.test(keyId) || !/^[A-Z0-9]{10}$/.test(teamId)) throw new Error('APNs key or team id is invalid.');
  const key = createPrivateKey(await readFile(keyFile, 'utf8'));
  let jwt = '', issuedAt = 0;
  const sessions = new Map();

  // Apple accepts a provider token for an hour and rejects refreshing more than every 20 minutes.
  function bearer() {
    const now = Math.floor(Date.now() / 1000);
    if (!jwt || now - issuedAt > 45 * 60) {
      const unsigned = base64url(JSON.stringify({ alg: 'ES256', kid: keyId })) + '.' + base64url(JSON.stringify({ iss: teamId, iat: now }));
      const signature = createSign('SHA256').update(unsigned).sign({ key, dsaEncoding: 'ieee-p1363' });
      jwt = unsigned + '.' + base64url(signature);
      issuedAt = now;
    }
    return jwt;
  }

  function session(environment) {
    const existing = sessions.get(environment);
    if (existing && !existing.closed && !existing.destroyed) return existing;
    const created = connect(hosts[environment]);
    const forget = () => { if (sessions.get(environment) === created) sessions.delete(environment); };
    created.on('error', forget).on('close', forget).on('goaway', forget);
    created.setTimeout(10 * 60 * 1000, () => created.close());
    sessions.set(environment, created);
    return created;
  }

  function sendOne(item) {
    return new Promise(resolve => {
      const { token, environment, payload, expiration } = item ?? {};
      if (typeof token !== 'string' || !deviceToken.test(token) || !hosts[environment]) { resolve({ status: 400, reason: 'BadDeviceToken' }); return; }
      const body = JSON.stringify(payload ?? {});
      if (Buffer.byteLength(body) > 4096) { resolve({ status: 413, reason: 'PayloadTooLarge' }); return; }
      let stream;
      try {
        stream = session(environment).request({
          ':method': 'POST', ':path': '/3/device/' + token,
          authorization: 'bearer ' + bearer(), 'apns-topic': topic, 'apns-push-type': 'alert', 'apns-priority': '10',
          'apns-expiration': String(Number.isSafeInteger(expiration) ? expiration : 0), 'content-type': 'application/json',
        });
      } catch { resolve({ status: 503, reason: 'ConnectionFailed' }); return; }
      let status = 0, data = '';
      stream.setTimeout(15000, () => stream.close(constants.NGHTTP2_CANCEL));
      stream.on('response', headers => { status = Number(headers[':status']) || 0; });
      stream.setEncoding('utf8');
      stream.on('data', chunk => { if (data.length < 2048) data += chunk; });
      stream.on('end', () => {
        let reason = null;
        try { reason = data ? JSON.parse(data).reason ?? null : null; } catch { /* Keep the status. */ }
        resolve({ status: status || 503, reason });
      });
      stream.on('error', () => resolve({ status: 503, reason: 'StreamError' }));
      stream.end(body);
    });
  }

  async function handle(request) {
    if (request.method !== 'POST' || request.url !== 'https://apns.internal/send') return new Response(null, { status: 404 });
    let notifications;
    try { ({ notifications } = await request.json()); } catch { return new Response(null, { status: 400 }); }
    if (!Array.isArray(notifications) || notifications.length > MAX_PER_REQUEST) return new Response(null, { status: 400 });
    const results = new Array(notifications.length);
    let next = 0;
    await Promise.all(Array.from({ length: Math.min(CONCURRENCY, notifications.length) }, async () => {
      while (next < notifications.length) { const index = next++; results[index] = await sendOne(notifications[index]); }
    }));
    return Response.json({ results });
  }

  return { handle, close() { for (const value of sessions.values()) value.close(); sessions.clear(); } };
}
