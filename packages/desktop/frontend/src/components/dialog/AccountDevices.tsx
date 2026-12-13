/** Account settings → signed-in devices and account deletion. */
import { Laptop, Loader2, Monitor, Smartphone, Tablet } from 'lucide-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { useTranslation } from '@/i18n/useI18n';
import {
	accountDeletionCapability, deleteAccount, desktopDeviceId, listAccountDevices, registerDesktopDevice,
	sendAccountDeletionCode, signOutAccountDevice, signOutAllAccountDevices,
	type AccountDevice, type DeletionCapability,
} from '@/lib/accountDevices';
import { signOutAccount } from '@/utils/authLogout';

function DeviceIcon({ platform }: { platform: string }) {
	const Icon = /ios|iphone|android/i.test(platform) ? Smartphone : /ipad/i.test(platform) ? Tablet : /mac/i.test(platform) ? Laptop : Monitor;
	return <Icon className="size-[18px] shrink-0 text-muted-foreground" aria-hidden />;
}

export function AccountDevicesSection({ disabled }: { disabled?: boolean }) {
	const { t, i18n } = useTranslation();
	const [devices, setDevices] = useState<AccountDevice[] | null>(null);
	const [loadError, setLoadError] = useState(false);
	const [pending, setPending] = useState<AccountDevice | 'all' | null>(null);
	const [busy, setBusy] = useState(false);
	const [actionError, setActionError] = useState<string | null>(null);
	const [now, setNow] = useState(0);
	const self = useMemo(() => desktopDeviceId(), []);
	const relative = useMemo(() => new Intl.RelativeTimeFormat(i18n.language, { numeric: 'auto' }), [i18n.language]);

	const load = useCallback(async (signal?: AbortSignal) => {
		setLoadError(false);
		try {
			await registerDesktopDevice(signal).catch(() => undefined);
			const list = await listAccountDevices(signal);
			if (!signal?.aborted) { setNow(Date.now()); setDevices(list); }
		} catch { if (!signal?.aborted) setLoadError(true); }
	}, []);
	useEffect(() => { const controller = new AbortController(); void load(controller.signal); return () => controller.abort(); }, [load]);

	const lastActive = (device: AccountDevice) => {
		if (device.id === self) return t('settings.account.devices.activeNow');
		const minutes = Math.round((device.updated_at - now) / 60_000);
		const value = Math.abs(minutes) < 60 ? relative.format(minutes, 'minute')
			: Math.abs(minutes) < 1440 ? relative.format(Math.round(minutes / 60), 'hour')
				: relative.format(Math.round(minutes / 1440), 'day');
		return t('settings.account.devices.lastActive', { time: value });
	};

	const confirm = async () => {
		if (!pending) return;
		setBusy(true);
		setActionError(null);
		try {
			if (pending === 'all') {
				await signOutAllAccountDevices();
				await signOutAccount();
				return;
			}
			await signOutAccountDevice(pending.id);
			setPending(null);
			await load();
		} catch {
			setActionError(t('settings.account.devices.failed'));
		} finally { setBusy(false); }
	};

	const sorted = devices ? [...devices].sort((a, b) => Number(b.id === self) - Number(a.id === self) || b.updated_at - a.updated_at) : null;

	return (
		<section aria-labelledby="account-devices-heading" className="mb-8" data-testid="account-devices">
			<div className="mb-2 px-1">
				<h4 id="account-devices-heading" className="text-xs font-medium text-muted-foreground">{t('settings.account.devices.title')}</h4>
				<p className="mt-1 text-xs text-muted-foreground">{t('settings.account.devices.description')}</p>
			</div>
			<div className="divide-y divide-border overflow-hidden rounded-xl border border-border bg-card">
				{!sorted && !loadError && <div className="flex items-center gap-2 px-4 py-3.5 text-xs text-muted-foreground sm:px-5"><Loader2 className="size-3.5 animate-spin" />{t('authFlow.working')}</div>}
				{loadError && (
					<div className="flex items-center justify-between gap-4 px-4 py-3.5 text-xs sm:px-5">
						<span className="text-destructive">{t('settings.account.devices.loadError')}</span>
						<Button type="button" variant="secondary" size="sm" className="rounded-lg text-xs" onClick={() => void load()}>{t('authFlow.passkey.retry')}</Button>
					</div>
				)}
				{sorted?.map(device => (
					<div key={device.id} className="flex items-center gap-3.5 px-4 py-3 sm:px-5">
						<DeviceIcon platform={device.platform} />
						<div className="min-w-0 flex-1">
							<div className="flex items-center gap-2">
								<span className="truncate text-sm font-medium">{device.name || t('settings.account.devices.unknown')}</span>
								{device.id === self && <span className="shrink-0 rounded-full bg-primary-soft px-1.5 py-px text-[11px] font-medium text-primary">{t('settings.account.devices.thisDevice')}</span>}
							</div>
							<div className="mt-0.5 text-xs text-muted-foreground">{lastActive(device)}</div>
						</div>
						{device.id !== self && (
							<Button type="button" variant="ghost" size="sm" className="shrink-0 rounded-lg text-xs text-muted-foreground hover:text-destructive"
								disabled={disabled || busy} onClick={() => { setActionError(null); setPending(device); }}>
								{t('settings.account.devices.signOut')}
							</Button>
						)}
					</div>
				))}
				{sorted && (
					<div className="flex flex-wrap items-center justify-between gap-3 bg-muted/30 px-4 py-2.5 sm:px-5">
						<span className="text-xs text-muted-foreground">{t('settings.account.devices.allHint')}</span>
						<Button type="button" variant="ghost" size="sm" className="rounded-lg text-xs text-destructive hover:bg-destructive-soft hover:text-destructive"
							disabled={disabled || busy} onClick={() => { setActionError(null); setPending('all'); }}>
							{t('settings.account.devices.signOutAll')}
						</Button>
					</div>
				)}
			</div>
			<Dialog open={!!pending} onOpenChange={open => { if (!open && !busy) setPending(null); }}>
				<DialogContent showCloseButton={false}>
					<DialogHeader>
						<DialogTitle>{pending === 'all' ? t('settings.account.devices.confirmAllTitle') : t('settings.account.devices.confirmTitle', { name: pending?.name ?? '' })}</DialogTitle>
						<DialogDescription>{pending === 'all' ? t('settings.account.devices.confirmAllBody') : t('settings.account.devices.confirmBody')}</DialogDescription>
					</DialogHeader>
					{actionError && <p role="alert" className="text-xs text-destructive">{actionError}</p>}
					<DialogFooter>
						<Button type="button" variant="outline" disabled={busy} onClick={() => setPending(null)}>{t('common.cancel')}</Button>
						<Button type="button" variant="destructive" disabled={busy} onClick={() => void confirm()}>
							{busy && <Loader2 className="size-4 animate-spin" />}
							{pending === 'all' ? t('settings.account.devices.signOutAll') : t('settings.account.devices.signOut')}
						</Button>
					</DialogFooter>
				</DialogContent>
			</Dialog>
		</section>
	);
}

/** Permanent deletion with an email code, as on iOS. Apple- or QQ-only accounts are sent to the app. */
export function DeleteAccountDialog({ open, email, onClose }: { open: boolean; email: string; onClose: () => void }) {
	const { t } = useTranslation();
	const [capability, setCapability] = useState<DeletionCapability | null>(null);
	const [capabilityError, setCapabilityError] = useState(false);
	const [code, setCode] = useState('');
	const [sent, setSent] = useState(false);
	const [sending, setSending] = useState(false);
	const [confirmed, setConfirmed] = useState(false);
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState<string | null>(null);

	useEffect(() => {
		if (!open) { setCode(''); setSent(false); setConfirmed(false); setError(null); return; }
		const controller = new AbortController();
		setCapability(null); setCapabilityError(false);
		accountDeletionCapability(controller.signal).then(setCapability).catch(() => { if (!controller.signal.aborted) setCapabilityError(true); });
		return () => controller.abort();
	}, [open]);

	const emailFlow = capability ? capability.emailRequired !== false && !capability.appleRequired : false;
	const sendCode = async () => {
		setSending(true); setError(null);
		try { await sendAccountDeletionCode(); setSent(true); }
		catch (failure) { setError(failure instanceof Error ? failure.message : t('settings.account.delete.failed')); }
		finally { setSending(false); }
	};
	const submit = async () => {
		setBusy(true); setError(null);
		try { await deleteAccount(code); await signOutAccount(); }
		catch (failure) { setError(failure instanceof Error ? failure.message : t('settings.account.delete.failed')); setBusy(false); }
	};

	return (
		<Dialog open={open} onOpenChange={value => { if (!value && !busy) onClose(); }}>
			<DialogContent showCloseButton={false} className="sm:max-w-md">
				<DialogHeader>
					<DialogTitle>{t('settings.account.delete.title')}</DialogTitle>
					<DialogDescription>{t('settings.account.delete.body')}</DialogDescription>
				</DialogHeader>
				{!capability && !capabilityError && <div className="flex items-center gap-2 text-xs text-muted-foreground"><Loader2 className="size-3.5 animate-spin" />{t('authFlow.working')}</div>}
				{capabilityError && <p role="alert" className="text-xs text-destructive">{t('settings.account.delete.loadError')}</p>}
				{capability && !emailFlow && <p className="rounded-lg bg-muted/60 px-3 py-2.5 text-xs leading-5 text-muted-foreground">{t('settings.account.delete.useApp')}</p>}
				{capability && emailFlow && (
					<form id="delete-account" className="space-y-4" onSubmit={event => { event.preventDefault(); if (confirmed && code.length === 6 && !busy) void submit(); }}>
						<div className="space-y-2">
							<label htmlFor="delete-account-code" className="block text-xs font-medium">{t('settings.account.delete.code', { email })}</label>
							<div className="flex gap-2">
								<input id="delete-account-code" inputMode="numeric" autoComplete="one-time-code" maxLength={6} value={code} disabled={busy}
									onChange={event => setCode(event.target.value.replace(/\D/g, '').slice(0, 6))}
									className="h-8 w-full rounded-lg border border-input bg-muted px-3 font-mono text-sm tracking-[0.3em] outline-none focus:ring-2 focus:ring-ring" />
								<Button type="button" variant="secondary" size="sm" className="h-8 shrink-0 rounded-lg text-xs" disabled={sending || busy} onClick={() => void sendCode()}>
									{sending && <Loader2 className="size-3.5 animate-spin" />}{sent ? t('settings.account.delete.resend') : t('settings.account.delete.send')}
								</Button>
							</div>
						</div>
						<label className="flex cursor-pointer items-start gap-2.5 text-xs leading-5">
							<input type="checkbox" checked={confirmed} disabled={busy} onChange={event => setConfirmed(event.target.checked)} className="mt-0.5 size-3.5 accent-destructive" />
							{t('settings.account.delete.confirm')}
						</label>
					</form>
				)}
				{error && <p role="alert" className="text-xs text-destructive">{error}</p>}
				<DialogFooter>
					<Button type="button" variant="outline" disabled={busy} onClick={onClose}>{t('common.cancel')}</Button>
					{emailFlow && (
						<Button type="submit" form="delete-account" variant="destructive" disabled={busy || !confirmed || code.length !== 6}>
							{busy && <Loader2 className="size-4 animate-spin" />}{t('settings.account.delete.action')}
						</Button>
					)}
				</DialogFooter>
			</DialogContent>
		</Dialog>
	);
}
