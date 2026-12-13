// Forced update for Covey Desktop: the server's version rule (GET /mobile/app-version?platform=desktop).
// Desktop has no app store, so the server holds the version published on the website (latestVersion);
// minimumVersion can force an update on its own. Every failure is "unknown": nothing is blocked
// offline or when the server does not know the route.

export const APP_VERSION_PATH = '/mobile/app-version?platform=desktop';
export const APP_VERSION_SERVICES = Object.freeze([
  'https://api.cogniticteam.com',
  'https://api-global.cogniticteam.com',
  'https://api.cogniticteam.com.cn',
]);
const VERSION = /^\d{1,4}(?:\.\d{1,4}){0,3}$/;

export function parseVersion(value) {
  const text = String(value ?? '').trim().replace(/^v/i, '').split('-', 1)[0];
  return VERSION.test(text) ? text.split('.').map(Number) : null;
}

export function compareVersions(left, right) {
  const a = parseVersion(left), b = parseVersion(right);
  if (!a || !b) return null;
  for (let i = 0; i < Math.max(a.length, b.length); i += 1) {
    if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0) ? 1 : -1;
  }
  return 0;
}

/** The version to install, or null when the installed version may be used. */
export function requiredDesktopVersion(installed, policy) {
  if (!parseVersion(installed) || !policy || typeof policy !== 'object') return null;
  const minimum = parseVersion(policy.minimumVersion) ? policy.minimumVersion : null;
  const latest = policy.requireLatest === true && parseVersion(policy.latestVersion) ? policy.latestVersion : null;
  const below = [minimum, latest].filter(version => version && compareVersions(installed, version) < 0);
  if (!below.length) return null;
  return below.reduce((newest, version) => compareVersions(version, newest) > 0 ? version : newest);
}

/** The first service that answers with a rule; null when none does. */
export async function fetchDesktopVersionPolicy(fetcher, services = APP_VERSION_SERVICES) {
  const attempt = async origin => {
    const response = await fetcher(origin + APP_VERSION_PATH, {
      credentials: 'omit', redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(8000),
    });
    if (!response.ok) throw Error(`app-version ${response.status}`);
    const policy = await response.json();
    if (!policy || typeof policy !== 'object' || typeof policy.requireLatest !== 'boolean') throw Error('app-version format');
    return policy;
  };
  try { return await Promise.any(services.map(attempt)); }
  catch { return null; }
}

/**
 * { status: 'required', version, message } | { status: 'current' } | { status: 'unknown' }
 */
export async function checkDesktopVersionPolicy({ installed, fetcher, services }) {
  const policy = await fetchDesktopVersionPolicy(fetcher, services);
  if (!policy) return { status: 'unknown' };
  const version = requiredDesktopVersion(installed, policy);
  if (!version) return { status: 'current' };
  const message = typeof policy.message === 'string' && policy.message.trim() ? policy.message.trim().slice(0, 500) : null;
  return { status: 'required', version, message };
}
