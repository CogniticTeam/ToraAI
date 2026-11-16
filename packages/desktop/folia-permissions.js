import {FOLIA_ORIGIN} from './folia-controller.js';

export const FOLIA_PARTITION = 'persist:tora-folia';
const preparedSessions = new WeakMap();

/** Embedded files are updated with Tora; an old PWA must not serve a previous app bundle. */
export function prepareFoliaSession(musicSession) {
  if (!preparedSessions.has(musicSession)) {
    const pending = musicSession.clearStorageData({ origin:FOLIA_ORIGIN, storages:['serviceworkers'] })
      .then(() => musicSession.clearCache())
      .catch(error => { preparedSessions.delete(musicSession); throw error; });
    preparedSessions.set(musicSession,pending);
  }
  return preparedSessions.get(musicSession);
}
export function isFoliaDocument(value) {
  try {return new URL(value).origin === FOLIA_ORIGIN;} catch {return false;}
}
export function foliaPermissionAllowed(permission, origin, details = {}) {
  if (!isFoliaDocument(origin)) return false;
  if (permission === 'fileSystem') return details.fileAccessType === 'readable';
  return permission === 'fullscreen' || permission === 'clipboard-sanitized-write';
}
export function configureFoliaSession(musicSession) {
  musicSession.setPermissionCheckHandler((_contents,permission,origin,details) => foliaPermissionAllowed(permission,origin,details));
  musicSession.setPermissionRequestHandler((contents,permission,callback,details) =>
    callback(foliaPermissionAllowed(permission,details?.requestingUrl || contents.getURL(),details)));
}
