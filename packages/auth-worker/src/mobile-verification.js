const DEFAULT_SITE_KEY = '0x4AAAAAAE2FjA84FfwMA5BX';
const ACTIONS = ['login', 'register', 'free_trial'];
const THEMES = ['light', 'dark'];
const SECURITY_HEADERS = {
  'cache-control': 'no-store',
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
  'x-frame-options': 'DENY',
  'cross-origin-resource-policy': 'same-origin',
  'permissions-policy': 'camera=(), microphone=(), geolocation=(), payment=()',
  'content-security-policy': "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
};
const failure = (status, message, headers = {}) => new Response(message, {
  status, headers: { ...SECURITY_HEADERS, 'content-type': 'text/plain; charset=utf-8', ...headers },
});

/** Public challenge document only. Authentication still uses server-side Siteverify. */
export function handleMobileVerification(request, env, url = new URL(request.url)) {
  if (request.method !== 'GET') return failure(405, 'Method Not Allowed', { allow: 'GET' });
  const query = url.searchParams;
  if ([...query.keys()].some(key => key !== 'action' && key !== 'theme')
    || query.getAll('action').length > 1 || query.getAll('theme').length > 1) {
    return failure(400, 'Invalid verification parameters');
  }
  const action = query.get('action') ?? 'login';
  const theme = query.get('theme') ?? 'light';
  if (!ACTIONS.includes(action) || !THEMES.includes(theme)) return failure(400, 'Invalid verification parameters');
  const sitekey = env.TURNSTILE_SITE_KEY === undefined ? DEFAULT_SITE_KEY : env.TURNSTILE_SITE_KEY;
  // Public production/test sitekeys are 24 characters; secrets and arbitrary markup are not sitekeys.
  if (typeof sitekey !== 'string' || sitekey.length !== 24 || !/^[0-3]x[A-Za-z0-9_-]{22}$/.test(sitekey)) {
    return failure(503, 'Verification service unavailable');
  }
  const nonce = Array.from(crypto.getRandomValues(new Uint8Array(18)), byte => byte.toString(16).padStart(2, '0')).join('');
  const csp = [
    "default-src 'none'",
    `script-src 'nonce-${nonce}' https://challenges.cloudflare.com`,
    `style-src 'nonce-${nonce}'`,
    // WebViews must permit Turnstile's normal about:blank/about:srcdoc frames.
    // Do not sandbox the document or require COEP: either can break the challenge.
    'frame-src https://challenges.cloudflare.com about:',
    'connect-src https://challenges.cloudflare.com',
    "base-uri 'none'", "object-src 'none'", "form-action 'none'", "frame-ancestors 'none'",
  ].join('; ');
  // Every interpolated value is either generated here or strictly allowlisted above.
  const html = `<!doctype html>
<html lang="zh-CN" data-theme="${theme}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Covey 人机验证</title>
<style nonce="${nonce}">
  html { color-scheme: light; background: #fff; color: #171717; font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif; }
  html[data-theme="dark"] { color-scheme: dark; background: #171717; color: #fafafa; }
  body { box-sizing: border-box; margin: 0; min-height: 100vh; min-height: 100svh; padding: 24px 8px; display: grid; place-items: center; }
  main { width: min(100%, 360px); display: grid; gap: 16px; text-align: center; }
  #verification-widget { min-height: 65px; }
  p { margin: 0; font-size: 14px; line-height: 1.6; }
  button { justify-self: center; min-height: 44px; padding: 8px 20px; border: 1px solid currentColor; border-radius: 8px; color: inherit; background: transparent; font: inherit; cursor: pointer; }
</style>
</head>
<body>
<main aria-label="人机验证">
  <div id="verification-widget"></div>
  <p id="verification-status" role="status" aria-live="polite" aria-atomic="true">正在加载人机验证…</p>
  <button id="verification-retry" type="button" hidden>重试验证</button>
  <noscript><p role="alert">请启用 JavaScript 后重新加载，以完成人机验证。</p></noscript>
</main>
<script nonce="${nonce}">
(() => {
  'use strict';
  // Only this trusted top-level document talks to the native handler, never a frame/message relay.
  if (window.top !== window.self) return;
  const configuration = ${JSON.stringify({ sitekey, action, theme })};
  const scriptNonce = document.currentScript.nonce;
  const widget = document.getElementById('verification-widget');
  const status = document.getElementById('verification-status');
  const retry = document.getElementById('verification-retry');
  let token = '', attempt = 0, widgetId = null, apiScript = null, loadTimer = null;

  function notify(state) {
    const bridge = window.webkit?.messageHandlers?.coveyVerification;
    if (typeof bridge?.postMessage !== 'function') return;
    try {
      bridge.postMessage(state === 'verified' ? { status: 'verified', token } : { status: state });
    } catch { /* Browser/native teardown must not hide the actual verification state. */ }
  }

  function start() {
    const generation = ++attempt;
    token = '';
    clearTimeout(loadTimer);
    loadTimer = null;
    if (widgetId !== null) {
      try { window.turnstile?.remove(widgetId); } catch { /* The container is cleared below as well. */ }
      widgetId = null;
    }
    if (apiScript) { apiScript.remove(); apiScript = null; }
    widget.replaceChildren();
    status.textContent = '正在加载人机验证…';
    retry.hidden = true;
    let active = true, rendered = false;
    const current = () => active && generation === attempt;
    function invalidate(state, message) {
      if (!current()) return;
      active = false;
      token = '';
      clearTimeout(loadTimer);
      loadTimer = null;
      status.textContent = message;
      retry.hidden = false;
      notify(state);
    }
    function render() {
      if (!current() || rendered) return;
      rendered = true;
      clearTimeout(loadTimer);
      loadTimer = null;
      if (typeof window.turnstile?.render !== 'function') {
        invalidate('error', '人机验证加载失败，请重试。');
        return;
      }
      status.textContent = '请完成人机验证。';
      try {
        widgetId = window.turnstile.render(widget, {
          ...configuration, size: 'flexible', 'response-field': false,
          retry: 'never', 'refresh-expired': 'never', 'refresh-timeout': 'never',
          callback(value) {
            if (!current()) return;
            if (typeof value !== 'string' || value.length === 0 || value.length > 2048) {
              invalidate('error', '人机验证失败，请重试。');
              return;
            }
            token = value;
            status.textContent = '验证已完成。';
            retry.hidden = true;
            notify('verified');
          },
          'expired-callback': () => invalidate('expired', '人机验证已过期，请重试。'),
          'timeout-callback': () => invalidate('error', '人机验证超时，请重试。'),
          'error-callback': () => { invalidate('error', '人机验证失败，请检查网络后重试。'); return true; },
        });
      } catch { invalidate('error', '人机验证加载失败，请重试。'); }
    }
    if (typeof window.turnstile?.render === 'function') { render(); return; }
    const script = document.createElement('script');
    apiScript = script;
    window.toraMobileVerificationReady = render;
    script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=toraMobileVerificationReady';
    script.nonce = scriptNonce;
    script.async = true;
    script.defer = true;
    function failLoad(message) {
      if (!current()) return;
      script.remove();
      if (apiScript === script) apiScript = null;
      invalidate('error', message);
    }
    script.onerror = () => failLoad('人机验证加载失败，请检查网络后重试。');
    loadTimer = setTimeout(() => failLoad('人机验证加载超时，请重试。'), 20000);
    document.head.appendChild(script);
  }
  retry.addEventListener('click', () => {
    token = '';
    notify('expired');
    start();
  });
  start();
})();
</script>
</body>
</html>`;
  return new Response(html, {
    headers: { ...SECURITY_HEADERS, 'content-type': 'text/html; charset=utf-8', 'content-security-policy': csp },
  });
}
