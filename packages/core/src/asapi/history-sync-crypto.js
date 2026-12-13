// End-to-end encryption for chat-history sync. Shared format with the iOS app (CryptoKit):
//
//   sync key K      32 random bytes, never sent in the clear.
//   subkeys         HMAC-SHA256(K, label) for label "covey-sync-enc-v1", "covey-sync-id-v1",
//                   "covey-sync-check-v1".
//   key check       base64url(HMAC-SHA256(K, "covey-sync-check-v1")) — lets a device confirm a key.
//   record id       base64url(HMAC-SHA256(idKey, recordKey)) — 43 characters; hides which records
//                   belong together. recordKey is "c:<conversation>" or "m:<conversation>:<message>".
//   payload         base64url(nonce[12] || AES-256-GCM(encKey, JSON, aad = record id)).
//   device keys     P-256 key agreement; public keys are raw uncompressed points (65 bytes).
//   key grant       wrapKey = HMAC-SHA256(ECDH(sender, target), "covey-sync-wrap-v1");
//                   wrapped = base64url(nonce[12] || AES-256-GCM(wrapKey, K, aad = target device id)).
//   pairing code    first 4 bytes of SHA-256(public key) as a big-endian integer, mod 1 000 000,
//                   zero-padded to 6 digits — shown on both devices before a grant.
import { webcrypto } from 'node:crypto';

const subtle = webcrypto.subtle;
const encoder = new TextEncoder();

export const b64u = bytes => Buffer.from(bytes).toString('base64url');
export const fromB64u = text => {
  if (typeof text !== 'string' || !/^[A-Za-z0-9_-]*$/.test(text)) throw new Error('invalid base64url');
  return new Uint8Array(Buffer.from(text, 'base64url'));
};

async function hmac(key, data) {
  const imported = await subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await subtle.sign('HMAC', imported, typeof data === 'string' ? encoder.encode(data) : data));
}

async function seal(rawKey, plaintext, aad) {
  const key = await subtle.importKey('raw', rawKey, 'AES-GCM', false, ['encrypt']);
  const nonce = webcrypto.getRandomValues(new Uint8Array(12));
  const sealed = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv: nonce, additionalData: encoder.encode(aad) }, key, plaintext));
  const out = new Uint8Array(12 + sealed.length);
  out.set(nonce); out.set(sealed, 12);
  return b64u(out);
}

async function open(rawKey, payload, aad) {
  const bytes = fromB64u(payload);
  if (bytes.length < 28) throw new Error('payload too short');
  const key = await subtle.importKey('raw', rawKey, 'AES-GCM', false, ['decrypt']);
  return new Uint8Array(await subtle.decrypt({ name: 'AES-GCM', iv: bytes.slice(0, 12), additionalData: encoder.encode(aad) }, key, bytes.slice(12)));
}

export function newSyncKey() {
  return webcrypto.getRandomValues(new Uint8Array(32));
}

/** The per-account keys every operation uses, derived once from K. */
export async function deriveKeys(syncKey) {
  if (!(syncKey instanceof Uint8Array) || syncKey.length !== 32) throw new Error('invalid sync key');
  const [enc, id, check] = await Promise.all(['covey-sync-enc-v1', 'covey-sync-id-v1', 'covey-sync-check-v1'].map(label => hmac(syncKey, label)));
  return {
    keyCheck: b64u(check),
    recordId: async recordKey => b64u(await hmac(id, recordKey)),
    seal: async (value, recordId) => seal(enc, encoder.encode(JSON.stringify(value)), recordId),
    open: async (payload, recordId) => JSON.parse(new TextDecoder().decode(await open(enc, payload, recordId))),
  };
}

export async function newDeviceKeys() {
  const pair = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
  return {
    privateKey: b64u(new Uint8Array(await subtle.exportKey('pkcs8', pair.privateKey))),
    publicKey: b64u(new Uint8Array(await subtle.exportKey('raw', pair.publicKey))),
  };
}

async function sharedSecret(privateKey, publicKey) {
  const own = await subtle.importKey('pkcs8', fromB64u(privateKey), { name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
  const other = await subtle.importKey('raw', fromB64u(publicKey), { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const bits = new Uint8Array(await subtle.deriveBits({ name: 'ECDH', public: other }, own, 256));
  return hmac(bits, 'covey-sync-wrap-v1');
}

export async function wrapSyncKey(syncKey, { privateKey, targetPublicKey, targetDevice }) {
  return seal(await sharedSecret(privateKey, targetPublicKey), syncKey, targetDevice);
}

export async function unwrapSyncKey(wrapped, { privateKey, senderPublicKey, device }) {
  const key = await open(await sharedSecret(privateKey, senderPublicKey), wrapped, device);
  if (key.length !== 32) throw new Error('invalid sync key');
  return key;
}

export async function pairingCode(publicKey) {
  const digest = new Uint8Array(await subtle.digest('SHA-256', fromB64u(publicKey)));
  const value = ((digest[0] << 24) >>> 0) + (digest[1] << 16) + (digest[2] << 8) + digest[3];
  return String(value % 1_000_000).padStart(6, '0');
}
