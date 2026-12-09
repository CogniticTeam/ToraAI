import { authJSON } from './auth-security.js';

// Keep the existing namespace available for rollback to the previous deployment.
export { AccountEvents } from './account-events.js';

const overseasAPI = 'https://api.cogniticteam.com';

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const startupProbe = request.method === 'POST' && url.pathname === '/auth/check' && url.search === '?tora_startup=1';
    if (startupProbe || (request.method === 'GET' && url.pathname.replace(/\/+$/, '') === '/geo')) {
      const candidate = request.cf?.country;
      const country = /^[A-Z]{2}$/.test(candidate ?? '') && !['XX', 'ZZ', 'T1'].includes(candidate)
        ? candidate : null;
      return authJSON({ country, regionalRouting: false });
    }
    if (request.method === 'GET') {
      const path = url.pathname.replace(/\/+$/, '');
      if (path === '/admin') return Response.redirect('https://cogniticteam.com.cn/admin', 302);
    }

    const upstream = new URL(overseasAPI);
    upstream.pathname = url.pathname;
    upstream.search = url.search;
    const forwarded = new Request(upstream, request);
    // Use the upstream host for TLS routing and ignore client-provided forwarding metadata.
    for (const name of ['host', 'forwarded', 'x-forwarded-for', 'x-forwarded-host', 'x-forwarded-port', 'x-forwarded-proto', 'x-real-ip']) {
      forwarded.headers.delete(name);
    }
    forwarded.headers.delete('x-tora-china-model-relay');
    if (/^\/mobile\/(?:official-models(?:\/|$)|live-voice$)/.test(url.pathname)) {
      if (!env.MOBILE_CHINA_RELAY_KEY) return authJSON({ detail: '特供版模型服务暂不可用。' }, 503);
      forwarded.headers.set('x-tora-china-model-relay', env.MOBILE_CHINA_RELAY_KEY);
    }
    try {
      return await fetch(forwarded, { redirect: 'manual', cache: 'no-store' });
    } catch {
      return authJSON({ detail: '服务暂时不可用，请稍后再试' }, 502);
    }
  },
};
