/** Signed-in devices of the account, shared with the iOS app (`/mobile/devices`). */
import { cloudFetch } from '@/utils/modelSync';

export interface AccountDevice {
	id: string;
	name: string;
	platform: string;
	/** Milliseconds since the epoch. */
	updated_at: number;
}

const DEVICE_KEY = 'covey_desktop_device_id';

function platform(): 'macos' | 'windows' | 'linux' {
	const bridge = (window as unknown as { toraWindow?: { platform?: string } }).toraWindow;
	const value = bridge?.platform ?? navigator.platform;
	if (/darwin|mac/i.test(value)) return 'macos';
	if (/win/i.test(value)) return 'windows';
	return 'linux';
}

/** Stable per-install id, so re-registering updates the same row. */
export function desktopDeviceId(): string {
	let id = localStorage.getItem(DEVICE_KEY);
	if (!id || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)) {
		id = crypto.randomUUID();
		localStorage.setItem(DEVICE_KEY, id);
	}
	return id;
}

function deviceName(): string {
	return { macos: 'Mac', windows: 'Windows PC', linux: 'Linux' }[platform()];
}

async function expectOk(response: Response) {
	if (response.ok) return;
	const body = await response.json().catch(() => ({})) as { detail?: string; message?: string };
	throw new Error(body.detail || body.message || `HTTP ${response.status}`);
}

/** Records this install against the current session; ties "sign out this device" to its token. */
export async function registerDesktopDevice(signal?: AbortSignal): Promise<void> {
	const response = await cloudFetch('/mobile/devices', {
		method: 'POST', signal,
		body: JSON.stringify({ id: desktopDeviceId(), name: deviceName(), platform: platform() }),
	});
	await expectOk(response);
}

export async function listAccountDevices(signal?: AbortSignal): Promise<AccountDevice[]> {
	const response = await cloudFetch('/mobile/devices', { signal });
	await expectOk(response);
	const body = await response.json() as { devices?: AccountDevice[] };
	return Array.isArray(body.devices) ? body.devices : [];
}

export async function signOutAccountDevice(id: string): Promise<void> {
	if (!/^[\w-]{1,100}$/.test(id)) throw new Error('invalid device');
	await expectOk(await cloudFetch(`/mobile/devices/${id}`, { method: 'DELETE' }));
}

/** Ends every session of the account, this one included. */
export async function signOutAllAccountDevices(): Promise<void> {
	await expectOk(await cloudFetch('/mobile/devices/logout-all', { method: 'POST', body: '{}' }));
}

export interface DeletionCapability { appleRequired: boolean; revocationAvailable: boolean; emailRequired?: boolean }

export async function accountDeletionCapability(signal?: AbortSignal): Promise<DeletionCapability> {
	const response = await cloudFetch('/account/deletion/capability', { signal });
	await expectOk(response);
	return response.json();
}

export async function sendAccountDeletionCode(): Promise<void> {
	await expectOk(await cloudFetch('/account/deletion/code', { method: 'POST', body: '{}' }));
}

export async function deleteAccount(code: string): Promise<void> {
	await expectOk(await cloudFetch('/account', { method: 'DELETE', body: JSON.stringify({ confirmation: 'DELETE', code }) }));
}
