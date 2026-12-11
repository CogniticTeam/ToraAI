/**
 * covey://passkey?flow=<64 hex>&code=<XXXX-XXXX>
 *
 * The browser passkey page opens this link when it finishes. It only brings Covey to the front
 * and hands the flow id and one-time return code to the renderer, which polls the API with them.
 * Pure Node so it can be tested without Electron.
 */
export const PASSKEY_SCHEME = 'covey';

export function parsePasskeyLink(raw) {
  let url;
  try { url = new URL(String(raw)); } catch { return null; }
  if (url.protocol !== `${PASSKEY_SCHEME}:` || url.hostname !== 'passkey') return null;
  const flow = url.searchParams.get('flow') ?? '';
  const code = url.searchParams.get('code');
  if (!/^[a-f0-9]{64}$/.test(flow)) return null;
  if (code !== null && !/^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$/.test(code)) return null;
  return { flow, code };
}

/** Windows and Linux pass the link as a command-line argument. */
export function passkeyLinkFromArgv(argv) {
  for (const arg of argv ?? []) {
    if (typeof arg === 'string' && arg.toLowerCase().startsWith(`${PASSKEY_SCHEME}://`)) {
      const link = parsePasskeyLink(arg);
      if (link) return link;
    }
  }
  return null;
}
