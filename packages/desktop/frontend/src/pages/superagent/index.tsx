import { useQuery, useQueryClient } from '@tanstack/react-query';
import {
	CircleAlert,
	Ellipsis,
	ExternalLink,
	FolderOpen,
	GitBranch,
	GitPullRequest,
	Loader2,
	MessageSquareText,
	RefreshCw,
	RotateCcw,
	Square,
	Trash2,
	X,
} from 'lucide-react';
import { type ReactNode, useEffect, useMemo, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { toast } from 'sonner';

import { ApiError } from '@/api/client';
import {
	LIVE_TICKET_STATUSES,
	superagentApi,
	type SuperagentConfig,
	type SuperagentDecision,
	type SuperagentTicket,
	type SuperagentTicketStatus,
} from '@/api/superagent';
import { Button } from '@/components/ui/button';
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuSeparator, DropdownMenuTrigger } from '@/components/ui/dropdown-menu';
import { DropdownSelect } from '@/components/ui/dropdown-select';
import { Switch } from '@/components/ui/switch';
import { useAgents } from '@/hooks/useAgents';
import { useTranslation } from '@/i18n/useI18n';
import { cn } from '@/lib/utils';

type Tab = 'tickets' | 'settings' | 'activity';
type Draft = Pick<SuperagentConfig, 'repo' | 'repo_path' | 'handle' | 'allowlist' | 'permission_mode' | 'poll_seconds' | 'max_active' | 'reply_language'>;

const STATUS_TONE: Record<SuperagentTicketStatus, string> = {
	queued: 'bg-muted-foreground/50',
	running: 'bg-primary',
	needs_person: 'bg-amber-500',
	waiting: 'bg-muted-foreground/50',
	failed: 'bg-destructive',
	done: 'bg-emerald-500',
	stopped: 'bg-muted-foreground/40',
};

const INPUT = 'h-8 w-full rounded-lg border border-input bg-background px-2.5 text-[13px] outline-none transition-shadow placeholder:text-muted-foreground focus:border-ring focus:ring-2 focus:ring-ring/20 disabled:opacity-60';

function useRelativeTime() {
	const { i18n } = useTranslation();
	return useMemo(() => {
		const format = new Intl.RelativeTimeFormat(i18n.language, { numeric: 'auto', style: 'short' });
		return (value: string | null | undefined) => {
			const time = value ? Date.parse(value) : NaN;
			if (!Number.isFinite(time)) return '';
			const seconds = Math.round((time - Date.now()) / 1000);
			const abs = Math.abs(seconds);
			if (abs < 45) return format.format(0, 'second');
			if (abs < 3600) return format.format(Math.round(seconds / 60), 'minute');
			if (abs < 86400) return format.format(Math.round(seconds / 3600), 'hour');
			return format.format(Math.round(seconds / 86400), 'day');
		};
	}, [i18n.language]);
}

function errorText(error: unknown) {
	return error instanceof ApiError ? error.detail : error instanceof Error ? error.message : String(error);
}

function toDraft(config: SuperagentConfig): Draft {
	return {
		repo: config.repo, repo_path: config.repo_path, handle: config.handle, allowlist: config.allowlist,
		permission_mode: config.permission_mode, poll_seconds: config.poll_seconds, max_active: config.max_active,
		reply_language: config.reply_language,
	};
}

export function SuperagentPage() {
	const { t } = useTranslation();
	const queryClient = useQueryClient();
	const [tab, setTab] = useState<Tab>('tickets');
	const [polling, setPolling] = useState(false);
	const [toggling, setToggling] = useState(false);
	const relative = useRelativeTime();

	const status = useQuery({ queryKey: ['superagent', 'status'], queryFn: superagentApi.status, refetchInterval: 15_000 });
	const tickets = useQuery({ queryKey: ['superagent', 'tickets'], queryFn: superagentApi.tickets, refetchInterval: 10_000 });
	const github = useQuery({ queryKey: ['superagent', 'github'], queryFn: superagentApi.github, staleTime: 60_000 });
	const config = status.data?.config;
	const configured = !!(config?.repo && config.repo_path && config.allowlist.length);
	const refresh = () => queryClient.invalidateQueries({ queryKey: ['superagent'] });

	const toggle = async (enabled: boolean) => {
		setToggling(true);
		try { await superagentApi.update({ enabled }); await refresh(); }
		catch (error) { toast.error(errorText(error)); }
		finally { setToggling(false); }
	};
	const pollNow = async () => {
		setPolling(true);
		try { await superagentApi.poll(); await refresh(); }
		catch (error) { toast.error(errorText(error)); }
		finally { setPolling(false); }
	};

	const liveCount = tickets.data?.tickets.filter(ticket => LIVE_TICKET_STATUSES.has(ticket.status)).length ?? 0;

	return (
		<div className="flex size-full p-2">
			<main className="flex h-full min-h-0 min-w-0 flex-1 flex-col overflow-hidden rounded-[22px] bg-card shadow-panel" data-testid="superagent-page">
				<div data-window-drag-region className="app-drag flex flex-wrap items-start justify-between gap-4 px-6 pt-5">
					<div className="min-w-0">
						<h1 className="text-2xl font-semibold tracking-[-0.01em]">{t('superagent.title')}</h1>
						<p className="mt-1 text-sm text-muted-foreground">{t('superagent.subtitle')}</p>
					</div>
					<div className="app-no-drag flex items-center gap-3 pt-1">
						{config?.enabled && (
							<span className="hidden items-center gap-1.5 text-xs text-muted-foreground md:flex">
								{status.data?.last_error
									? <><CircleAlert className="size-3.5 text-destructive" />{t('superagent.pollFailed')}</>
									: status.data?.last_poll_at ? t('superagent.lastChecked', { time: relative(status.data.last_poll_at) }) : t('superagent.waitingFirstCheck')}
							</span>
						)}
						<Button variant="outline" size="sm" disabled={!config?.enabled || polling} onClick={() => void pollNow()}>
							{polling ? <Loader2 className="animate-spin" /> : <RefreshCw />}{t('superagent.checkNow')}
						</Button>
						<label className="flex items-center gap-2 text-[13px] font-medium">
							<Switch checked={!!config?.enabled} disabled={!config || toggling || (!configured && !config?.enabled)} onCheckedChange={value => void toggle(value)} aria-label={t('superagent.enable')} />
							{config?.enabled ? t('superagent.on') : t('superagent.off')}
						</label>
					</div>
				</div>

				<div className="app-no-drag mt-4 flex gap-5 border-b border-border px-6" role="tablist">
					{(['tickets', 'settings', 'activity'] as const).map(key => (
						<button key={key} type="button" role="tab" aria-selected={tab === key} onClick={() => setTab(key)}
							className={cn('relative -mb-px flex h-9 items-center gap-1.5 border-b-2 text-[13px] font-medium transition-colors',
								tab === key ? 'border-foreground text-foreground' : 'border-transparent text-muted-foreground hover:text-foreground')}>
							{t(`superagent.tabs.${key}`)}
							{key === 'tickets' && liveCount > 0 && <span className="rounded-full bg-muted px-1.5 text-[11px] leading-[18px] tabular-nums text-muted-foreground">{liveCount}</span>}
						</button>
					))}
				</div>

				<div className="min-h-0 flex-1 overflow-y-auto">
					<div className="w-full max-w-[920px] px-6 py-6">
						{status.data?.last_error && config?.enabled && (
							<Notice tone="error" className="mb-5">{t('superagent.lastError', { error: status.data.last_error })}</Notice>
						)}
						{tab === 'tickets' && (
							<TicketList tickets={tickets.data?.tickets} loading={tickets.isPending} configured={configured} enabled={!!config?.enabled}
								onConfigure={() => setTab('settings')} onChanged={refresh} />
						)}
						{tab === 'settings' && config && (
							<SettingsForm config={config} github={github.data} githubLoading={github.isPending} onSaved={refresh} />
						)}
						{tab === 'activity' && <ActivityList />}
					</div>
				</div>
			</main>
		</div>
	);
}

function Notice({ tone, children, className }: { tone: 'error' | 'warning' | 'info'; children: ReactNode; className?: string }) {
	return (
		<div role={tone === 'error' ? 'alert' : 'status'} className={cn('flex items-start gap-2.5 rounded-xl border px-3.5 py-3 text-[13px] leading-5',
			tone === 'error' && 'border-destructive/25 bg-destructive-soft text-destructive',
			tone === 'warning' && 'border-amber-500/25 bg-amber-500/8 text-foreground',
			tone === 'info' && 'border-border bg-muted/50 text-muted-foreground', className)}>
			<CircleAlert className={cn('mt-0.5 size-4 shrink-0', tone === 'warning' && 'text-amber-600 dark:text-amber-400')} />
			<div className="min-w-0 flex-1 break-words">{children}</div>
		</div>
	);
}

function StatusLabel({ status }: { status: SuperagentTicketStatus }) {
	const { t } = useTranslation();
	return (
		<span className="inline-flex shrink-0 items-center gap-1.5 text-xs text-muted-foreground">
			<span className={cn('size-1.5 rounded-full', STATUS_TONE[status], status === 'running' && 'animate-pulse')} aria-hidden />
			{t(`superagent.status.${status}`)}
		</span>
	);
}

function TicketList({ tickets, loading, configured, enabled, onConfigure, onChanged }: {
	tickets?: SuperagentTicket[];
	loading: boolean;
	configured: boolean;
	enabled: boolean;
	onConfigure: () => void;
	onChanged: () => void;
}) {
	const { t } = useTranslation();
	if (loading) return <div className="grid place-items-center py-24"><Loader2 className="size-5 animate-spin text-muted-foreground" /></div>;
	const live = tickets?.filter(ticket => LIVE_TICKET_STATUSES.has(ticket.status)) ?? [];
	const ended = tickets?.filter(ticket => !LIVE_TICKET_STATUSES.has(ticket.status)) ?? [];
	if (!live.length && !ended.length) {
		return (
			<div className="flex flex-col items-center py-20 text-center">
				<div className="flex size-11 items-center justify-center rounded-xl bg-muted text-muted-foreground"><GitPullRequest className="size-5" /></div>
				<h2 className="mt-4 text-[15px] font-semibold">{configured ? t('superagent.empty.title') : t('superagent.setup.title')}</h2>
				<p className="mt-1.5 max-w-sm text-[13px] leading-5 text-muted-foreground">
					{configured ? (enabled ? t('superagent.empty.listening') : t('superagent.empty.paused')) : t('superagent.setup.description')}
				</p>
				{!configured && <Button className="mt-5" size="sm" onClick={onConfigure}>{t('superagent.setup.action')}</Button>}
				{!configured && (
					<ol className="mt-8 grid w-full max-w-lg gap-px overflow-hidden rounded-xl border border-border bg-border text-start text-[13px] sm:grid-cols-3">
						{(['github', 'repo', 'people'] as const).map((step, index) => (
							<li key={step} className="bg-card px-4 py-3.5">
								<div className="text-xs font-medium tabular-nums text-muted-foreground">{index + 1}</div>
								<div className="mt-1 font-medium">{t(`superagent.setup.steps.${step}.title`)}</div>
								<div className="mt-0.5 text-xs leading-[18px] text-muted-foreground">{t(`superagent.setup.steps.${step}.body`)}</div>
							</li>
						))}
					</ol>
				)}
			</div>
		);
	}
	return (
		<div className="space-y-8">
			{live.length > 0 && <TicketGroup title={t('superagent.groups.live')} tickets={live} onChanged={onChanged} />}
			{ended.length > 0 && <TicketGroup title={t('superagent.groups.ended')} tickets={ended} onChanged={onChanged} />}
		</div>
	);
}

function TicketGroup({ title, tickets, onChanged }: { title: string; tickets: SuperagentTicket[]; onChanged: () => void }) {
	return (
		<section>
			<h2 className="mb-2 px-1 text-xs font-medium text-muted-foreground">{title}</h2>
			<ul className="divide-y divide-border overflow-hidden rounded-xl border border-border">
				{tickets.map(ticket => <TicketRow key={ticket.id} ticket={ticket} onChanged={onChanged} />)}
			</ul>
		</section>
	);
}

function TicketRow({ ticket, onChanged }: { ticket: SuperagentTicket; onChanged: () => void }) {
	const { t } = useTranslation();
	const navigate = useNavigate();
	const { agents } = useAgents();
	const relative = useRelativeTime();
	const [busy, setBusy] = useState(false);
	const live = LIVE_TICKET_STATUSES.has(ticket.status);
	const act = async (action: 'stop' | 'retry' | 'cleanup') => {
		setBusy(true);
		try { await superagentApi.act(ticket.id, action); onChanged(); }
		catch (error) { toast.error(errorText(error)); }
		finally { setBusy(false); }
	};
	const openSession = () => {
		const agentId = agents[0]?.id;
		if (ticket.session_id && agentId) navigate(`/chat/${agentId}/${ticket.session_id}`);
	};
	return (
		<li className={cn('group flex items-center gap-4 bg-card px-4 py-3 transition-colors', ticket.session_id && 'cursor-pointer hover:bg-row-hover/60')}
			onClick={event => { if (!(event.target as HTMLElement).closest('a,button,[role=menu]')) openSession(); }}>
			<div className="min-w-0 flex-1">
				<div className="flex min-w-0 items-baseline gap-2">
					<span className="shrink-0 text-[13px] tabular-nums text-muted-foreground">#{ticket.thread.number}</span>
					<span className="truncate text-sm font-medium">{ticket.thread.title || t('superagent.untitled')}</span>
				</div>
				<div className="mt-1 flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground">
					<span>@{ticket.request.author}</span>
					<span className="inline-flex min-w-0 items-center gap-1"><GitBranch className="size-3 shrink-0" /><span className="truncate font-mono text-[11px]">{ticket.branch}</span></span>
					{ticket.pull && (
						<a href={ticket.pull.url} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 hover:text-foreground">
							<GitPullRequest className="size-3" />#{ticket.pull.number} · {t(`superagent.pullState.${ticket.pull.state}`, { defaultValue: ticket.pull.state })}
						</a>
					)}
					<span>{relative(ticket.updated_at)}</span>
				</div>
				{ticket.error && <div className="mt-1.5 line-clamp-2 text-xs text-destructive">{ticket.error}</div>}
			</div>
			<StatusLabel status={ticket.status} />
			<div className="flex shrink-0 items-center gap-1">
				<DropdownMenu>
					<DropdownMenuTrigger asChild>
						<Button variant="ghost" size="icon-sm" aria-label={t('superagent.actions.more')} disabled={busy}>
							{busy ? <Loader2 className="animate-spin" /> : <Ellipsis />}
						</Button>
					</DropdownMenuTrigger>
					<DropdownMenuContent align="end" className="w-48">
						{ticket.session_id && <DropdownMenuItem onSelect={openSession}><MessageSquareText />{t('superagent.actions.open')}</DropdownMenuItem>}
						{ticket.thread.url && <DropdownMenuItem asChild><a href={ticket.thread.url} target="_blank" rel="noreferrer"><ExternalLink />{t('superagent.actions.github')}</a></DropdownMenuItem>}
						{live && <DropdownMenuItem onSelect={() => void act('retry')}><RotateCcw />{t('superagent.actions.retry')}</DropdownMenuItem>}
						{live && <DropdownMenuSeparator />}
						{live && <DropdownMenuItem variant="destructive" onSelect={() => void act('stop')}><Square />{t('superagent.actions.stop')}</DropdownMenuItem>}
						{!live && !ticket.worktree_removed && <DropdownMenuItem onSelect={() => void act('cleanup')}><Trash2 />{t('superagent.actions.cleanup')}</DropdownMenuItem>}
					</DropdownMenuContent>
				</DropdownMenu>
			</div>
		</li>
	);
}

function Field({ label, hint, children, htmlFor }: { label: string; hint?: string; children: ReactNode; htmlFor?: string }) {
	return (
		<div className="grid gap-x-8 gap-y-2 px-4 py-3.5 sm:grid-cols-[minmax(0,220px)_minmax(0,1fr)] sm:items-center">
			<div>
				<label htmlFor={htmlFor} className="text-[13px] font-medium">{label}</label>
				{hint && <p className="mt-0.5 text-xs leading-[18px] text-muted-foreground">{hint}</p>}
			</div>
			<div className="min-w-0">{children}</div>
		</div>
	);
}

function Section({ title, children }: { title: string; children: ReactNode }) {
	return (
		<section>
			<h2 className="mb-2 px-1 text-xs font-medium text-muted-foreground">{title}</h2>
			<div className="divide-y divide-border rounded-xl border border-border">{children}</div>
		</section>
	);
}

function AllowlistInput({ value, onChange, disabled }: { value: string[]; onChange: (value: string[]) => void; disabled?: boolean }) {
	const { t } = useTranslation();
	const [text, setText] = useState('');
	const commit = () => {
		const names = text.split(/[\s,，]+/).map(name => name.replace(/^@/, '').trim()).filter(Boolean);
		if (names.length) onChange([...new Set([...value, ...names])]);
		setText('');
	};
	return (
		<div className={cn('flex min-h-8 flex-wrap items-center gap-1.5 rounded-lg border border-input bg-background px-1.5 py-1 focus-within:border-ring focus-within:ring-2 focus-within:ring-ring/20', disabled && 'opacity-60')}>
			{value.map(name => (
				<span key={name} className="inline-flex h-6 items-center gap-1 rounded-md bg-muted ps-2 pe-1 text-xs">
					@{name}
					<button type="button" disabled={disabled} aria-label={t('superagent.settings.removePerson', { name })} onClick={() => onChange(value.filter(item => item !== name))}
						className="flex size-4 items-center justify-center rounded text-muted-foreground hover:bg-background hover:text-foreground"><X className="size-3" /></button>
				</span>
			))}
			<input id="superagent-allowlist" value={text} disabled={disabled} onChange={event => setText(event.target.value)} onBlur={commit}
				onKeyDown={event => {
					if ((event.key === 'Enter' || event.key === ',' || event.key === ' ') && !event.nativeEvent.isComposing) { event.preventDefault(); commit(); }
					if (event.key === 'Backspace' && !text && value.length) onChange(value.slice(0, -1));
				}}
				placeholder={value.length ? '' : t('superagent.settings.allowlistPlaceholder')}
				className="h-6 min-w-[120px] flex-1 bg-transparent px-1 text-[13px] outline-none placeholder:text-muted-foreground" />
		</div>
	);
}

function SettingsForm({ config, github, githubLoading, onSaved }: {
	config: SuperagentConfig;
	github?: { ok: boolean; login?: string; error?: string };
	githubLoading: boolean;
	onSaved: () => void;
}) {
	const { t } = useTranslation();
	const { agents } = useAgents();
	const [draft, setDraft] = useState<Draft>(() => toDraft(config));
	const [saving, setSaving] = useState(false);
	const [error, setError] = useState<string | null>(null);
	useEffect(() => { setDraft(toDraft(config)); }, [config]);
	const dirty = JSON.stringify(draft) !== JSON.stringify(toDraft(config));
	const set = <K extends keyof Draft>(key: K, value: Draft[K]) => { setDraft(current => ({ ...current, [key]: value })); setError(null); };
	const bridge = (window as unknown as { toraWindow?: { openFolderDialog?: () => Promise<string | null> } }).toraWindow;

	const save = async () => {
		setSaving(true);
		setError(null);
		try {
			// Agent roles are gone: tickets always run on the built-in agent.
			await superagentApi.update({ ...draft, agent_id: config.agent_id || agents[0]?.id || '' });
			toast.success(t('superagent.settings.saved'));
			onSaved();
		} catch (failure) { setError(errorText(failure)); }
		finally { setSaving(false); }
	};

	const modes = (['accept_edits', 'default', 'dont_ask', 'bypass'] as const).map(mode => ({ value: mode, label: t(`permission-mode.${mode}`) }));
	const intervals = [30, 60, 300, 900].map(seconds => ({ value: String(seconds), label: t('superagent.settings.every', { count: seconds >= 60 ? seconds / 60 : seconds, unit: t(seconds >= 60 ? 'superagent.settings.minutes' : 'superagent.settings.seconds') }) }));
	if (!intervals.some(option => option.value === String(draft.poll_seconds))) intervals.push({ value: String(draft.poll_seconds), label: `${draft.poll_seconds}s` });

	return (
		<form className="space-y-7" onSubmit={event => { event.preventDefault(); if (dirty && !saving) void save(); }}>
			<div className="flex items-center gap-3 rounded-xl border border-border px-4 py-3">
				<div className={cn('size-2 shrink-0 rounded-full', githubLoading ? 'bg-muted-foreground/40' : github?.ok ? 'bg-emerald-500' : 'bg-amber-500')} aria-hidden />
				<div className="min-w-0 flex-1 text-[13px]">
					{githubLoading ? t('superagent.github.checking')
						: github?.ok ? <>{t('superagent.github.connected')} <span className="font-medium">@{github.login}</span></>
							: <>{t('superagent.github.missing')} <code className="rounded bg-muted px-1 py-0.5 font-mono text-xs">gh auth login</code></>}
				</div>
			</div>

			<Section title={t('superagent.settings.repository')}>
				<Field label={t('superagent.settings.repo')} hint={t('superagent.settings.repoHint')} htmlFor="superagent-repo">
					<input id="superagent-repo" className={INPUT} value={draft.repo} placeholder="owner/name" spellCheck={false} onChange={event => set('repo', event.target.value)} />
				</Field>
				<Field label={t('superagent.settings.path')} hint={t('superagent.settings.pathHint')} htmlFor="superagent-path">
					<div className="flex gap-2">
						<input id="superagent-path" className={cn(INPUT, 'font-mono text-xs')} value={draft.repo_path} placeholder="/Users/me/code/project" spellCheck={false} onChange={event => set('repo_path', event.target.value)} />
						{bridge?.openFolderDialog && (
							<Button type="button" variant="outline" size="sm" className="h-8 shrink-0" onClick={async () => { const dir = await bridge.openFolderDialog?.(); if (dir) set('repo_path', dir); }}>
								<FolderOpen />{t('superagent.settings.choose')}
							</Button>
						)}
					</div>
				</Field>
			</Section>

			<Section title={t('superagent.settings.access')}>
				<Field label={t('superagent.settings.handle')} hint={t('superagent.settings.handleHint')} htmlFor="superagent-handle">
					<input id="superagent-handle" className={cn(INPUT, 'max-w-[200px]')} value={draft.handle} spellCheck={false} onChange={event => set('handle', event.target.value)} />
				</Field>
				<Field label={t('superagent.settings.allowlist')} hint={t('superagent.settings.allowlistHint')} htmlFor="superagent-allowlist">
					<AllowlistInput value={draft.allowlist} onChange={value => set('allowlist', value)} />
				</Field>
			</Section>

			<Section title={t('superagent.settings.execution')}>
				<Field label={t('superagent.settings.permission')} hint={t(`permission-mode.${draft.permission_mode}-desc`)}>
					<DropdownSelect value={draft.permission_mode} onChange={value => set('permission_mode', value as Draft['permission_mode'])} options={modes} className="max-w-[240px]" aria-label={t('superagent.settings.permission')} />
				</Field>
				{draft.permission_mode === 'bypass' && <div className="px-4 py-3"><Notice tone="warning">{t('superagent.settings.bypassWarning')}</Notice></div>}
				<Field label={t('superagent.settings.concurrency')} hint={t('superagent.settings.concurrencyHint')}>
					<DropdownSelect value={String(draft.max_active)} onChange={value => set('max_active', Number(value))} className="max-w-[120px]"
						options={[1, 2, 3, 4, 6, 8].map(count => ({ value: String(count), label: String(count) }))} aria-label={t('superagent.settings.concurrency')} />
				</Field>
				<Field label={t('superagent.settings.interval')}>
					<DropdownSelect value={String(draft.poll_seconds)} onChange={value => set('poll_seconds', Number(value))} options={intervals} className="max-w-[160px]" aria-label={t('superagent.settings.interval')} />
				</Field>
				<Field label={t('superagent.settings.language')} hint={t('superagent.settings.languageHint')}>
					<DropdownSelect value={draft.reply_language} onChange={value => set('reply_language', value as Draft['reply_language'])} className="max-w-[160px]"
						options={[{ value: 'zh', label: '简体中文' }, { value: 'en', label: 'English' }]} aria-label={t('superagent.settings.language')} />
				</Field>
			</Section>

			{(dirty || error) && <div className="sticky bottom-0 -mx-6 flex items-center justify-end gap-3 border-t border-border bg-card/95 px-6 py-3 backdrop-blur">
				{error && <p role="alert" className="me-auto text-xs text-destructive">{error}</p>}
				<Button type="button" variant="ghost" size="sm" disabled={!dirty || saving} onClick={() => { setDraft(toDraft(config)); setError(null); }}>{t('common.cancel')}</Button>
				<Button type="submit" size="sm" disabled={!dirty || saving}>{saving && <Loader2 className="animate-spin" />}{t('superagent.settings.save')}</Button>
			</div>}
		</form>
	);
}

function ActivityList() {
	const { t, i18n } = useTranslation();
	const decisions = useQuery({ queryKey: ['superagent', 'decisions'], queryFn: superagentApi.decisions, refetchInterval: 20_000 });
	const format = useMemo(() => new Intl.DateTimeFormat(i18n.language, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' }), [i18n.language]);
	if (decisions.isPending) return <div className="grid place-items-center py-24"><Loader2 className="size-5 animate-spin text-muted-foreground" /></div>;
	const list = decisions.data?.decisions ?? [];
	if (!list.length) return <p className="py-20 text-center text-[13px] text-muted-foreground">{t('superagent.activity.empty')}</p>;
	return (
		<div>
			<p className="mb-3 px-1 text-xs text-muted-foreground">{t('superagent.activity.description')}</p>
			<ul className="divide-y divide-border overflow-hidden rounded-xl border border-border">
				{list.map((item: SuperagentDecision, index) => (
					<li key={`${item.at}-${index}`} className="flex items-center gap-4 px-4 py-2.5 text-[13px]">
						<time className="w-28 shrink-0 text-xs tabular-nums text-muted-foreground" dateTime={item.at}>{format.format(Date.parse(item.at))}</time>
						<span className="w-28 shrink-0 truncate">@{item.author}</span>
						<a href={item.url} target="_blank" rel="noreferrer" className="w-14 shrink-0 tabular-nums text-muted-foreground hover:text-foreground">#{item.thread}</a>
						<span className={cn('min-w-0 flex-1 truncate', item.action === 'ignore' ? 'text-muted-foreground' : 'text-foreground')}>
							{t(`superagent.activity.actions.${item.action}`)} · {t(`superagent.activity.reasons.${item.reason}`, { defaultValue: item.reason })}
						</span>
					</li>
				))}
			</ul>
		</div>
	);
}
