import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

const usableKey = key => Boolean(key?.publicKey && key?.version && key?.sk);

/** Initialize the provider's playback protocol once; failed attempts may be retried. */
export function createNeteaseRuntime({ directory, getPublicKey, generateDeviceId, timeoutMs = 8000 }) {
  let ready, pending;
  const keyPath = join(directory, 'xeapi_public_key');
  const devicePath = join(directory, 'netease-device-id');
  async function initialize() {
    let deviceId;
    try { deviceId = (await readFile(devicePath, 'utf8')).trim(); } catch {}
    if (!deviceId) {
      deviceId = generateDeviceId();
      await writeFile(devicePath, deviceId, { mode: 0o600 });
    }
    let cached;
    try { cached = JSON.parse(await readFile(keyPath, 'utf8')); } catch {}
    // The protocol state belongs to this generated device, never to a Tora account.
    if (cached?.deviceId !== deviceId || !usableKey(cached)) cached = undefined;
    let timer;
    try {
      const key = await Promise.race([
        getPublicKey(cached || {}, deviceId),
        new Promise((_, reject) => { timer = setTimeout(() => reject(Error('Music protocol initialization timed out')), timeoutMs); }),
      ]);
      if (!usableKey(key)) throw Error('Invalid music protocol initialization response');
      await writeFile(keyPath, JSON.stringify({ ...key, deviceId }), { mode: 0o600 });
    } catch (error) {
      if (!cached) throw error;
    } finally { clearTimeout(timer); }
    return deviceId;
  }
  return {
    prepare() {
      if (ready) return Promise.resolve(ready);
      if (!pending) pending = initialize().then(deviceId => (ready = deviceId)).finally(() => { pending = undefined; });
      return pending;
    },
  };
}
