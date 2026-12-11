// In-app passkeys on macOS (native/passkeys.mm).
//
// The renderer gets WebAuthn options from the API, the main process shows the system passkey
// sheet over the Covey window, and the renderer sends the result back to the API. Only
// cogniticteam.com is accepted as relying party. When this is unavailable (unsigned dev build,
// Windows, the site association not verified yet) the renderer uses the browser hand-off.
import { createRequire } from 'node:module';

export const PASSKEY_RP_ID = 'cogniticteam.com';
const require = createRequire(import.meta.url);

let addon;
function loadAddon() {
	if (addon !== undefined) return addon;
	try { addon = require('./native/build/covey_passkeys.node'); }
	catch { addon = null; }
	return addon;
}

/** Signed release builds on macOS. COVEY_NATIVE_PASSKEYS=1 forces it on for testing. */
export function nativePasskeysAvailable(app) {
	if (process.platform !== 'darwin') return false;
	if (!app.isPackaged && process.env.COVEY_NATIVE_PASSKEYS !== '1') return false;
	return !!loadAddon();
}

const fromB64url = value => {
	if (typeof value !== 'string' || !/^[A-Za-z0-9_-]*$/.test(value)) throw new Error('invalid base64url');
	return Buffer.from(value, 'base64url');
};
const toB64url = buffer => Buffer.from(buffer).toString('base64url');
const credentialIds = list => (Array.isArray(list) ? list : []).slice(0, 64).map(item => fromB64url(item?.id));
const verification = value => (['required', 'preferred', 'discouraged'].includes(value) ? value : 'required');

/**
 * Runs one ceremony. `options` is the PublicKeyCredential*OptionsJSON the API returned.
 * Resolves with the RegistrationResponseJSON / AuthenticationResponseJSON the API verifies.
 * Rejects with {code:'canceled'|'failed'|'invalid', message}.
 */
export async function runNativePasskey(window, purpose, options) {
	const native = loadAddon();
	if (!native) throw { code: 'failed', message: 'native passkeys unavailable' };
	if (!options || typeof options !== 'object') throw { code: 'invalid', message: 'missing options' };
	const handle = window.getNativeWindowHandle();
	if (purpose === 'register') {
		const rpId = options.rp?.id;
		if (rpId !== PASSKEY_RP_ID) throw { code: 'invalid', message: 'unexpected relying party' };
		const result = await native.register(handle, {
			rpId,
			challenge: fromB64url(options.challenge),
			userId: fromB64url(options.user?.id),
			userName: String(options.user?.name || '').slice(0, 256),
			userVerification: verification(options.authenticatorSelection?.userVerification),
			exclude: credentialIds(options.excludeCredentials),
		});
		const id = toB64url(result.credentialId);
		return {
			id, rawId: id, type: 'public-key', authenticatorAttachment: 'platform', clientExtensionResults: {},
			response: { clientDataJSON: toB64url(result.clientDataJSON), attestationObject: toB64url(result.attestationObject), transports: ['hybrid', 'internal'] },
		};
	}
	if (purpose !== 'login') throw { code: 'invalid', message: 'unknown purpose' };
	if (options.rpId !== PASSKEY_RP_ID) throw { code: 'invalid', message: 'unexpected relying party' };
	const result = await native.authenticate(handle, {
		rpId: options.rpId,
		challenge: fromB64url(options.challenge),
		allow: credentialIds(options.allowCredentials),
		userVerification: verification(options.userVerification),
	});
	const id = toB64url(result.credentialId);
	return {
		id, rawId: id, type: 'public-key', authenticatorAttachment: 'platform', clientExtensionResults: {},
		response: {
			clientDataJSON: toB64url(result.clientDataJSON),
			authenticatorData: toB64url(result.authenticatorData),
			signature: toB64url(result.signature),
			...(result.userHandle?.length ? { userHandle: toB64url(result.userHandle) } : {}),
		},
	};
}
