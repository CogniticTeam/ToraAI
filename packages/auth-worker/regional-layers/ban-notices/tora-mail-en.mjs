// English-only email for everything the API sends through Resend, in a calm product-notice style:
// a centered illustration, a heading, one line of text and one button.
//
// Verification codes are not written into the email. The email carries a one-time link
// ({API}/email-code/<token>, valid 10 minutes). The link opens a page that says the code is for the
// Covey app; its button then shows the code to type into the app. The code is stored only
// AES-GCM-encrypted with a key derived from the link token, and rows are looked up by the token's hash,
// so the database alone can't recover a code or a link.

const SITE = 'https://cogniticteam.com';
export const APP_URL = SITE + '/tochat/';
export const POLICY_URL = SITE + '/policies/agent-model-usage/';
const LOGO_URL = SITE + '/tora-mark-transparent.png';
const ART = { mail: SITE + '/email/mail.png', lock: SITE + '/email/lock.png', welcome: SITE + '/email/welcome.png' };
const SUPPORT = 'support@ohfun.online';
const LINK_TTL_MS = 10 * 60 * 1000;
export const FROM = 'Covey <noreply@cogniticteam.com>';

let linkOrigin = 'https://api.cogniticteam.com';
/** Public origin of the API that serves /email-code/ for this deployment. */
export function setLinkOrigin(origin) { linkOrigin = String(origin).replace(/\/+$/, ''); }

export const escapeHtml = (value) => String(value).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
const link = (href, text) => `<a href="${href}" style="color:#2b2b28;text-decoration:underline;">${text}</a>`;
const FONT = "-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif";

function shell(preheader, inner) {
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escapeHtml(preheader)}</title></head>
<body style="margin:0;padding:0;background:#f0f1f5;">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;">${escapeHtml(preheader)}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:#f0f1f5;"><tr><td align="center" style="padding:24px 12px;">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" border="0" style="width:100%;max-width:600px;background:#ffffff;">
<tr><td align="center" style="padding:48px 40px 8px;">
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>
<td style="padding-right:10px;vertical-align:middle;"><img src="${LOGO_URL}" width="40" height="40" alt="" style="display:block;border:0;"></td>
<td style="vertical-align:middle;font-family:Georgia,'Times New Roman',serif;font-size:34px;letter-spacing:-0.5px;color:#141413;">Covey</td>
</tr></table></td></tr>
${inner}
</table>
<p style="margin:20px 0 0;font-family:Arial,sans-serif;font-size:12px;color:#8a8a86;">This is an automated message. Please do not reply to this email.</p>
</td></tr></table></body></html>`;
}

const button = ({ label, href }, align = 'left') => `<table role="presentation" cellpadding="0" cellspacing="0" border="0" align="${align}" style="margin:4px ${align === 'center' ? 'auto' : '0'} 32px;"><tr><td style="border-radius:12px;background:#141413;"><a href="${href}" target="_blank" style="display:inline-block;padding:16px 34px;font-family:${FONT};font-size:17px;font-weight:600;color:#ffffff;text-decoration:none;border-radius:12px;">${label}</a></td></tr></table>`;

/** Centered notice: illustration, heading, short text, one button, optional small print. */
function hero({ preheader, art, heading, text, action, fine }) {
  return shell(preheader, `<tr><td align="center" style="padding:56px 48px 56px;font-family:${FONT};">
<img src="${art}" width="180" height="150" alt="" style="display:block;margin:0 auto 48px;border:0;">
<h1 style="margin:0 0 20px;font-size:30px;line-height:1.25;font-weight:700;color:#141413;">${heading}</h1>
<p style="margin:0 0 36px;font-size:18px;line-height:1.6;color:#2b2b28;">${text}</p>
${button(action, 'center')}
${fine ? `<p style="clear:both;margin:0;padding-top:8px;font-size:14px;line-height:1.6;color:#8a8a86;">${fine}</p>` : ''}
</td></tr>`);
}

/** Letter: greeting, paragraphs, optional list and button, signature, reference. */
export function layout({ preheader, paragraphs = [], list, action, after = [], signature = ['Regards', "Cognitic's Safeguards Team"], reference }) {
  const p = (html) => `<p style="margin:0 0 24px;font-size:17px;line-height:1.75;color:#2b2b28;">${html}</p>`;
  const items = list?.length ? `<ul style="margin:0 0 28px;padding-left:22px;font-size:17px;line-height:1.9;color:#2b2b28;">${list.map((li) => `<li>${li}</li>`).join('')}</ul>` : '';
  return shell(preheader, `<tr><td style="padding:48px 56px 48px;font-family:${FONT};">
${p('Hello,')}
${paragraphs.map(p).join('\n')}
${items}
${action ? button(action) : ''}
<div style="clear:both;"></div>
${after.map(p).join('\n')}
${signature.map(p).join('\n')}
${reference ? `<p style="margin:8px 0 0;font-size:14px;line-height:1.8;color:#8a8a86;word-break:break-all;">Reference: ${escapeHtml(reference)}</p>` : ''}
</td></tr>`);
}

// ---------- verification codes ----------

const CODE_PURPOSES = {
  login: { subject: 'Secure link to sign in to Covey', heading: 'Sign in to Covey', text: 'Click the button below to finish signing in.', button: 'Sign in', page: 'This sign-in is for the Covey app', reveal: 'Sign in with verification code', done: 'finish signing in' },
  signup: { subject: 'Verify your email for Covey', heading: 'Verify your email', text: 'Click the button below to finish creating your Covey account.', button: 'Verify email', page: 'This verification is for the Covey app', reveal: 'Show verification code', done: 'finish creating your account' },
  reset: { subject: 'Reset your Covey password', heading: 'Reset your password', text: 'Click the button below to reset your Covey password.', button: 'Reset password', page: 'This password reset is for the Covey app', reveal: 'Show verification code', done: 'reset your password' },
  delete: { subject: 'Confirm your Covey account deletion', heading: 'Confirm account deletion', text: 'Click the button below to get the code that confirms deleting your Covey account.', button: 'Get deletion code', page: 'This confirmation is for the Covey app', reveal: 'Show verification code', done: 'confirm the deletion' },
  verify: { subject: 'Verify your email for Covey', heading: 'Verify your email', text: 'Click the button below to verify your email address.', button: 'Verify email', page: 'This verification is for the Covey app', reveal: 'Show verification code', done: 'verify your email' },
};

/** Maps the API's purpose or (legacy Chinese) label to an English purpose key. */
export function codePurpose(labelOrPurpose) {
  const s = String(labelOrPurpose ?? '').toLowerCase();
  if (CODE_PURPOSES[s]) return s;
  if (/注销|delete|deletion/.test(s)) return 'delete';
  if (/重置|reset/.test(s)) return 'reset';
  if (/注册|sign-?up|register/.test(s)) return 'signup';
  if (/登录|sign-?in|login/.test(s)) return 'login';
  return 'verify';
}

const enc = new TextEncoder();
const b64url = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const unb64url = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
const sha = async (text) => new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(text)));
const hex = (bytes) => [...bytes].map((b) => b.toString(16).padStart(2, '0')).join('');
const tokenId = async (token) => hex(await sha('covey-email-code-id:' + token));
const tokenKey = async (token, usage) => crypto.subtle.importKey('raw', await sha('covey-email-code-key:' + token), 'AES-GCM', false, [usage]);

const linkTables = new WeakSet();
async function linkTable(db) {
  if (linkTables.has(db)) return;
  await db.prepare('CREATE TABLE IF NOT EXISTS email_code_links(id TEXT PRIMARY KEY, purpose TEXT NOT NULL, sealed TEXT NOT NULL, expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL)').bind().run();
  linkTables.add(db);
}

/** Stores the code behind a fresh one-time link and returns the link URL. */
export async function createCodeLink(env, purpose, code, now = Date.now()) {
  await linkTable(env.DB);
  const token = b64url(crypto.getRandomValues(new Uint8Array(32)));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await tokenKey(token, 'encrypt'), enc.encode(String(code))));
  await env.DB.prepare('DELETE FROM email_code_links WHERE expires_at<?').bind(now).run();
  await env.DB.prepare('INSERT INTO email_code_links(id,purpose,sealed,expires_at,created_at) VALUES(?,?,?,?,?)')
    .bind(await tokenId(token), purpose, b64url(iv) + '.' + b64url(sealed), now + LINK_TTL_MS, now).run();
  return `${linkOrigin}/email-code/${token}`;
}

async function openCodeLink(env, token, now = Date.now()) {
  await linkTable(env.DB);
  const row = await env.DB.prepare('SELECT purpose, sealed, expires_at FROM email_code_links WHERE id=?').bind(await tokenId(token)).first();
  if (!row || row.expires_at < now) return null;
  const [iv, data] = row.sealed.split('.').map(unb64url);
  const code = new TextDecoder().decode(await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, await tokenKey(token, 'decrypt'), data));
  return { purpose: CODE_PURPOSES[row.purpose] ? row.purpose : 'verify', code, minutesLeft: Math.max(1, Math.ceil((row.expires_at - now) / 60000)) };
}

/** Verification-code email: a button to the one-time code page (the code itself is not in the email). */
export async function codeEmail(env, labelOrPurpose, code) {
  const purpose = codePurpose(labelOrPurpose);
  const t = CODE_PURPOSES[purpose];
  const href = await createCodeLink(env, purpose, code);
  return {
    subject: t.subject,
    html: hero({
      preheader: t.heading,
      art: ART.mail,
      heading: t.heading,
      text: `${t.text} This link expires in 10 minutes.`,
      action: { label: t.button, href },
      fine: "If you didn't request this, you can safely ignore this email.",
    }),
  };
}

// ---------- the page behind the link ----------

const LOCK_SVG = `<svg width="168" height="140" viewBox="0 0 168 140" fill="none" stroke="#141413" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M60 56V36c0-14 10-24 24-24s24 10 24 24v20" /><path d="M71 56V38c0-8 5-14 13-14s13 6 13 14v18"/><path d="M38 58h92l1 72H37z" fill="#e8e8e6"/><rect x="14" y="74" width="140" height="34" rx="17" fill="#fff"/><g stroke-width="4"><path d="M48 82v18M40 86l16 10M56 86l-16 10"/><path d="M84 82v18M76 86l16 10M92 86l-16 10"/><path d="M120 82v18M112 86l16 10M128 86l-16 10"/></g></svg>`;

function page(title, body) {
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>${escapeHtml(title)} · Covey</title>
<style>
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:flex;flex-direction:column;align-items:center;background:#fff;color:#141413;font-family:${FONT}}
header{padding:56px 24px 0;display:flex;align-items:center;gap:10px;font-family:Georgia,'Times New Roman',serif;font-size:34px;letter-spacing:-.5px}
header img{width:38px;height:38px}
main{flex:1;width:100%;max-width:560px;padding:0 24px 80px;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center}
h1{margin:40px 0 14px;font-family:Georgia,'Times New Roman',serif;font-weight:400;font-size:32px;line-height:1.25}
p{margin:0;color:#5f5f5a;font-size:17px;line-height:1.6}
button{margin-top:36px;padding:15px 30px;border:0;border-radius:12px;background:#141413;color:#fff;font:600 17px ${FONT};cursor:pointer}
button:focus-visible{outline:3px solid #8fb4ff;outline-offset:3px}
.code{margin:28px 0 6px;font:700 44px/1.1 'SF Mono',Menlo,Consolas,monospace;letter-spacing:12px;padding-left:12px;user-select:all}
.muted{font-size:15px;color:#8a8a86}
</style></head><body><header><img src="${LOGO_URL}" alt="">Covey</header><main>${body}</main></body></html>`;
}

function pageResponse(status, html) {
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'referrer-policy': 'no-referrer',
      'x-robots-tag': 'noindex, nofollow',
      'x-frame-options': 'DENY',
      'content-security-policy': "default-src 'none'; img-src https://cogniticteam.com; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
    },
  });
}

/** GET shows "this is for the app"; the button POSTs back to the same URL, which shows the code. */
export async function handleCodePage(request, env) {
  const token = new URL(request.url).pathname.split('/').filter(Boolean)[1] || '';
  const found = /^[A-Za-z0-9_-]{43}$/.test(token) ? await openCodeLink(env, token).catch(() => null) : null;
  if (!found) {
    return pageResponse(410, page('Link expired', `${LOCK_SVG}<h1>This link has expired</h1><p>Links work for 10 minutes. Request a new code in the Covey app.</p>`));
  }
  const t = CODE_PURPOSES[found.purpose];
  if (request.method !== 'POST') {
    return pageResponse(200, page(t.page, `${LOCK_SVG}<h1>${t.page}</h1><p>The next page shows a verification code. Enter it in the Covey app.</p><form method="post"><button type="submit">${t.reveal}</button></form>`));
  }
  const code = escapeHtml(found.code);
  return pageResponse(200, page('Your verification code', `${LOCK_SVG}<h1>Your verification code</h1><p>Enter this code in the Covey app to ${t.done}.</p>
<div class="code" id="code">${code}</div><p class="muted">Expires in ${found.minutesLeft} minute${found.minutesLeft === 1 ? '' : 's'}. Don't share it with anyone.</p>
<button type="button" id="copy">Copy code</button>
<script>document.getElementById('copy').onclick=function(){var b=this;navigator.clipboard.writeText('${code}').then(function(){b.textContent='Copied';setTimeout(function(){b.textContent='Copy code'},1600)})}</script>`));
}

// ---------- welcome, suspension, restore ----------

export function welcomeEmail() {
  return {
    subject: 'Welcome to Covey',
    html: hero({
      preheader: 'Your Covey account is ready.',
      art: ART.welcome,
      heading: 'Welcome to Covey',
      text: 'Your account is ready. Bring your favorite AI models together in one place, on the web, desktop and mobile.',
      action: { label: 'Open Covey', href: APP_URL },
      fine: `Questions or feedback? Write to us at ${link('mailto:' + SUPPORT, SUPPORT)}.`,
    }),
  };
}

function formatTime(ms) {
  try {
    return new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', year: 'numeric', month: 'long', day: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false }).format(new Date(ms)) + ' UTC';
  } catch { return new Date(ms).toISOString(); }
}

export function banEmail({ manual, manualReason, latestCase, reference }) {
  const policy = link(POLICY_URL, 'Agent and Model Usage Policy');
  const permanent = !manual && latestCase?.permanent;
  const until = !manual && !permanent && latestCase?.ban_until ? formatTime(latestCase.ban_until) : '';
  const first = manual
    ? `A review of activity associated with your account indicates you may be in violation of our ${policy}. As a result, we have put your access to Covey on hold.`
    : `An automated review of signals associated with your account indicates you may be in violation of our ${policy}. As a result, we have ${permanent ? 'permanently suspended' : 'put'} your access to Covey${permanent ? '' : ' on hold'}${until ? ` until ${escapeHtml(until)}` : ''}.`;
  const reason = manual ? manualReason : latestCase?.reason;
  const paragraphs = [first];
  // Emails are English only: a reason written in Chinese (or any CJK text) is left out.
  if (reason && !/[　-鿿가-힯＀-￯]/.test(reason)) paragraphs.push(`Details: ${escapeHtml(reason)}`);
  paragraphs.push('You can’t use Covey, but you can still log in to your account to:');
  return {
    subject: 'Your access to Covey is on hold',
    html: layout({
      preheader: 'Your access to Covey is on hold',
      paragraphs,
      list: ['Request a review of this decision', 'View the details of this case'],
      action: { label: 'Log in to request a review', href: APP_URL },
      after: [`Learn more about ${link(POLICY_URL, 'the appeals process')}.`],
      reference,
    }),
  };
}

export function restoreEmail({ reference }) {
  return {
    subject: 'Your access to Covey has been restored',
    html: layout({
      preheader: 'Your access to Covey has been restored',
      paragraphs: [
        'We reviewed your account and believe we made a mistake. We’ve restored your access to Covey, and we apologize for the disruption.',
        'If your paid plan was cancelled during the hold, you’ll need to subscribe again to use it. Plans through Apple may come back on their own.',
      ],
      action: { label: 'Open Covey', href: APP_URL },
      reference,
    }),
  };
}
