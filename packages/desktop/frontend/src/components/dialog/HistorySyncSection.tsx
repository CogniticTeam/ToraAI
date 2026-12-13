/** Settings → Data: end-to-end encrypted chat-history sync with the iOS app. */
import { Laptop, Loader2, LockKeyhole, Monitor, RefreshCw, Smartphone } from 'lucide-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import { ApiError, client } from '@/api/client';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { useTranslation } from '@/i18n/useI18n';
import { cn } from '@/lib/utils';

interface SyncDevice { id: string; name: string; platform: string; trusted: boolean; current: boolean; seenAt: number; code: string | null }
interface SyncStatus {
	enabled: boolean; joined: boolean; code: string | null; lastSync: string | null; lastError: string | null;
	bytes?: number; limit?: number; devices?: SyncDevice[]; error?: string;
}

const errorText = (error: unknown) => error instanceof ApiError ? error.detail : error instanceof Error ? error.message : String(error);

function DeviceIcon({ platform }: { platform: string }) {
	const Icon = platform === 'ios' ? Smartphone : platform === 'macos' ? Laptop : Monitor;
	return <Icon className="size-[18px] shrink-0 text-muted-foreground" aria-hidden />;
}

function formatBytes(bytes: number, language: string) {
	const units = ['B', 'KB', 'MB', 'GB'];
	let value = bytes, unit = 0;
	while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit += 1; }
	return `${new Intl.NumberFormat(language, { maximumFractionDigits: value < 10 && unit ? 1 : 0 }).format(value)} ${units[unit]}`;
}

export function HistorySyncSection() {
	const { t, i18n } = useTranslation();
	const [status, setStatus] = useState<SyncStatus | null>(null);
	const [busy, setBusy] = useState<string | null>(null);
	const [error, setError] = useState<string | null>(null);
	const [disableOpen, setDisableOpen] = useState(false);
	const relative = useMemo(() => new Intl.RelativeTimeFormat(i18n.language, { numeric: 'auto' }), [i18n.language]);
	const [now, setNow] = useState(0);

	const load = useCallback(async () => {
		try { setStatus(await client.get<SyncStatus>('/admin/history-sync', undefined, { silent: true })); setNow(Date.now()); }
		catch (failure) { setError(errorText(failure)); }
	}, []);
	useEffect(() => {
		void load();
		const timer = window.setInterval(() => void load(), 5000);
		return () => window.clearInterval(timer);
	}, [load]);

	const run = async (name: string, path: string, body?: unknown) => {
		setBusy(name); setError(null);
		try { setStatus(await client.post<SyncStatus>(path, body, undefined, { silent: true })); }
		catch (failure) { setError(errorText(failure)); }
		finally { setBusy(null); void load(); }
	};

	const ago = (iso: string | null) => {
		const time = iso ? Date.parse(iso) : NaN;
		if (!Number.isFinite(time) || !now) return '';
		const minutes = Math.round((time - now) / 60000);
		return Math.abs(minutes) < 1 ? t('historySync.justNow') : Math.abs(minutes) < 60 ? relative.format(minutes, 'minute') : relative.format(Math.round(minutes / 60), 'hour');
	};

	const pending = status?.devices?.filter(device => !device.trusted) ?? [];
	const trusted = status?.devices?.filter(device => device.trusted) ?? [];
	const percent = status?.limit ? Math.min(100, ((status.bytes ?? 0) / status.limit) * 100) : 0;

	return (
		<section className="rounded-xl border border-border bg-card" data-testid="history-sync">
			<div className="flex flex-wrap items-start justify-between gap-4 px-4 py-3.5 sm:px-5">
				<div className="min-w-0 flex-1">
					<div className="flex items-center gap-2 text-sm font-medium">
						{t('historySync.title')}
						{status?.enabled && status.joined && <span className="rounded-full bg-primary-soft px-1.5 py-px text-[11px] font-medium text-primary">{t('historySync.on')}</span>}
					</div>
					<p className="mt-0.5 max-w-[520px] text-xs leading-[18px] text-muted-foreground">{t('historySync.description')}</p>
				</div>
				{!status ? <Loader2 className="size-4 animate-spin text-muted-foreground" /> : !status.enabled ? (
					<Button type="button" size="sm" className="rounded-lg text-xs" disabled={!!busy} onClick={() => void run('enable', '/admin/history-sync/enable')}>
						{busy === 'enable' && <Loader2 className="size-3.5 animate-spin" />}{t('historySync.enable')}
					</Button>
				) : (
					<div className="flex items-center gap-2">
						{status.joined && (
							<Button type="button" variant="outline" size="sm" className="gap-1.5 rounded-lg text-xs" disabled={!!busy} onClick={() => void run('sync', '/admin/history-sync/sync')}>
								<RefreshCw className={cn('size-3.5', busy === 'sync' && 'animate-spin')} />{t('historySync.syncNow')}
							</Button>
						)}
						<Button type="button" variant="ghost" size="sm" className="rounded-lg text-xs text-muted-foreground" disabled={!!busy} onClick={() => setDisableOpen(true)}>{t('historySync.disable')}</Button>
					</div>
				)}
			</div>

			<div className="flex items-center gap-2 border-t border-border px-4 py-2.5 text-xs text-muted-foreground sm:px-5">
				<LockKeyhole className="size-3.5 shrink-0" aria-hidden />{t('historySync.privacy')}
			</div>

			{status?.enabled && !status.joined && (
				<div className="flex flex-wrap items-center gap-5 border-t border-border px-4 py-4 sm:px-5">
					<div className="font-mono text-2xl tracking-[0.25em] tabular-nums" aria-label={t('historySync.codeLabel')}>{status.code}</div>
					<p className="min-w-0 flex-1 text-xs leading-5 text-muted-foreground">{t('historySync.waiting')}</p>
				</div>
			)}

			{status?.enabled && status.joined && (
				<>
					{pending.map(device => (
						<div key={device.id} className="flex flex-wrap items-center gap-3.5 border-t border-border bg-amber-500/5 px-4 py-3 sm:px-5">
							<DeviceIcon platform={device.platform} />
							<div className="min-w-0 flex-1">
								<div className="text-sm font-medium">{t('historySync.pendingTitle', { name: device.name })}</div>
								<div className="mt-0.5 text-xs text-muted-foreground">{t('historySync.pendingHint')} <span className="font-mono text-[13px] tracking-[0.2em] text-foreground">{device.code}</span></div>
							</div>
							<Button type="button" variant="ghost" size="sm" className="rounded-lg text-xs text-muted-foreground" disabled={!!busy} onClick={() => void run('remove', '/admin/history-sync/remove', { device: device.id })}>{t('historySync.reject')}</Button>
							<Button type="button" size="sm" className="rounded-lg text-xs" disabled={!!busy} onClick={() => void run('approve', '/admin/history-sync/approve', { device: device.id })}>
								{busy === 'approve' && <Loader2 className="size-3.5 animate-spin" />}{t('historySync.approve')}
							</Button>
						</div>
					))}
					{trusted.map(device => (
						<div key={device.id} className="flex items-center gap-3.5 border-t border-border px-4 py-3 sm:px-5">
							<DeviceIcon platform={device.platform} />
							<div className="min-w-0 flex-1">
								<div className="flex items-center gap-2 text-sm">
									<span className="truncate">{device.name}</span>
									{device.current && <span className="shrink-0 text-xs text-muted-foreground">{t('historySync.thisDevice')}</span>}
								</div>
							</div>
							{!device.current && (
								<Button type="button" variant="ghost" size="sm" className="rounded-lg text-xs text-muted-foreground hover:text-destructive" disabled={!!busy} onClick={() => void run('remove', '/admin/history-sync/remove', { device: device.id })}>{t('historySync.remove')}</Button>
							)}
						</div>
					))}
					<div className="space-y-1.5 border-t border-border px-4 py-3 sm:px-5">
						<div className="flex items-center justify-between text-xs text-muted-foreground">
							<span>{status.lastSync ? t('historySync.lastSync', { time: ago(status.lastSync) }) : t('historySync.notYet')}</span>
							<span className="tabular-nums">{formatBytes(status.bytes ?? 0, i18n.language)} / {formatBytes(status.limit ?? 0, i18n.language)}</span>
						</div>
						<div className="h-1 overflow-hidden rounded-full bg-muted" role="progressbar" aria-valuenow={Math.round(percent)} aria-valuemin={0} aria-valuemax={100} aria-label={t('historySync.usage')}>
							<div className="h-full rounded-full bg-primary" style={{ width: `${Math.max(percent, percent ? 1 : 0)}%` }} />
						</div>
					</div>
				</>
			)}
			{(error || status?.lastError || status?.error) && (
				<div role="alert" className="border-t border-border px-4 py-2.5 text-xs text-destructive sm:px-5">{error || status?.lastError || status?.error}</div>
			)}

			<Dialog open={disableOpen} onOpenChange={open => { if (!busy) setDisableOpen(open); }}>
				<DialogContent showCloseButton={false} className="sm:max-w-md">
					<DialogHeader>
						<DialogTitle>{t('historySync.disableTitle')}</DialogTitle>
						<DialogDescription>{t('historySync.disableBody')}</DialogDescription>
					</DialogHeader>
					<DialogFooter className="sm:justify-between">
						<Button type="button" variant="ghost" className="text-destructive hover:bg-destructive-soft hover:text-destructive" disabled={!!busy}
							onClick={async () => { await run('disable', '/admin/history-sync/disable', { erase: true }); setDisableOpen(false); }}>{t('historySync.disableErase')}</Button>
						<div className="flex gap-2">
							<Button type="button" variant="outline" disabled={!!busy} onClick={() => setDisableOpen(false)}>{t('common.cancel')}</Button>
							<Button type="button" disabled={!!busy} onClick={async () => { await run('disable', '/admin/history-sync/disable', { erase: false }); setDisableOpen(false); }}>
								{busy === 'disable' && <Loader2 className="size-4 animate-spin" />}{t('historySync.disableHere')}
							</Button>
						</div>
					</DialogFooter>
				</DialogContent>
			</Dialog>
		</section>
	);
}
