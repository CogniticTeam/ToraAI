import { authJSON } from './auth-security.js';

const prefix = '/app-api';
const chinaAPI = 'https://api.cogniticteam.com.cn';

export default {
  fetch(request, env) {
    const source = new URL(request.url);
    if (source.hostname !== 'cogniticteam.com.cn' || !source.pathname.startsWith(prefix + '/')) {
      return authJSON({ detail: 'Not Found' }, 404);
    }
    const path = source.pathname.slice(prefix.length);
    const startupProbe = request.method === 'POST' && path === '/auth/check' && source.search === '?tora_startup=1';
    if (startupProbe || (path === '/geo' && request.method === 'GET')) {
      const candidate = request.cf?.country;
      const country = /^[A-Z]{2}$/.test(candidate ?? '') && !['XX', 'ZZ', 'T1'].includes(candidate) ? candidate : null;
      return authJSON({ country });
    }
    const accountBillingPath = /^\/billing\/app-store\/(?:account-token|transactions)\/?$/.test(path);
    if (!accountBillingPath && !/^\/(?:health|auth|account|mobile|models|tochat|asr|quota)(?:\/|$)/.test(path)) {
      return authJSON({ detail: 'Not Found' }, 404);
    }
    const target = new URL(chinaAPI);
    target.pathname = path;
    target.search = source.search;
    return env.CHINA_API.fetch(new Request(target, request));
  },
};
