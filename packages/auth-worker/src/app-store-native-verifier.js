import {SignedDataVerifier, VerificationException, VerificationStatus} from '@apple/app-store-server-library';
import {appleStoreRoots, coveyStoreAppID, coveyStoreBundleID} from './apple-store-roots.js';

const endpoint = 'https://app-store.internal/verify';
const operations = {
  transaction: 'verifyAndDecodeTransaction',
  notification: 'verifyAndDecodeNotification',
  renewal: 'verifyAndDecodeRenewalInfo',
};
const allowedEnvironments = new Set(['Production', 'Sandbox']);

export function createNativeAppStoreVerifier(bindings) {
  const verifiers = new Map();
  const appID = Number(bindings.APP_STORE_APPLE_ID ?? coveyStoreAppID);
  const roots = appleStoreRoots.map(certificate => Buffer.from(certificate, 'base64'));

  return async request => {
    if (request.url !== endpoint || request.method !== 'POST') return new Response(null, {status:404});
    let body;
    try {
      const raw = await request.text();
      if (Buffer.byteLength(raw) > 140 * 1024) return new Response(null, {status:413});
      body = JSON.parse(raw);
    } catch { return new Response(null, {status:400}); }
    const {kind, environment, signed} = body ?? {};
    if (!Object.hasOwn(operations, kind) || !allowedEnvironments.has(environment) ||
        typeof signed !== 'string' || !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(signed)) {
      return Response.json({code:'invalid_store_signature'}, {status:400});
    }

    try {
      if (!verifiers.has(environment)) {
        verifiers.set(environment, new SignedDataVerifier(roots, true, environment, coveyStoreBundleID, appID));
      }
      const claims = await verifiers.get(environment)[operations[kind]](signed);
      return Response.json(claims);
    } catch (error) {
      if (error instanceof VerificationException && error.status !== VerificationStatus.RETRYABLE_VERIFICATION_FAILURE) {
        const code = error.status === VerificationStatus.INVALID_ENVIRONMENT
          ? 'app_store_environment_mismatch' : 'invalid_store_signature';
        console.warn('[app-store-native] verification rejected', VerificationStatus[error.status] ?? 'unknown');
        return Response.json({code}, {status:400});
      }
      const cause = error?.cause?.code;
      const code = typeof cause === 'string' && /^[A-Z_0-9]{2,48}$/.test(cause) ? cause : 'verification_unavailable';
      console.warn('[app-store-native] verification unavailable', code);
      return Response.json({code:'app_store_retry'}, {status:503});
    }
  };
}
