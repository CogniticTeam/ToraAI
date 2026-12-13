import { Loader2, MessageSquare, Search, X } from 'lucide-react';
import { Dialog as DialogPrimitive } from 'radix-ui';
import { Fragment, useEffect, useMemo, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';

import { sessionHistoryKind } from '../../../../../core/src/session-mode.js';
import type { SessionView } from '@/api';
import { sessionApi, type SessionSearchHit } from '@/api/session';
import { Kbd } from '@/components/ui/kbd';
import { useTranslation } from '@/i18n/useI18n';
import { cn } from '@/lib/utils';

type Row = { id: string; name: string; updatedAt: string; snippet: string };
type Group = { key: string; rows: Row[] };

const DAY = 86_400_000;

function groupKey(updatedAt: string, now: number): string {
	const start = new Date(now);
	start.setHours(0, 0, 0, 0);
	const time = Date.parse(updatedAt);
	if (!Number.isFinite(time) || time >= start.getTime()) return 'today';
	if (time >= start.getTime() - DAY) return 'yesterday';
	if (time >= start.getTime() - 6 * DAY) return 'week';
	if (time >= start.getTime() - 29 * DAY) return 'month';
	return 'older';
}

/** Highlights every query term inside `text` without touching the markup around it. */
function Highlight({ text, terms }: { text: string; terms: string[] }) {
	if (!terms.length || !text) return <>{text}</>;
	const escaped = terms.map(term => term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
	const parts = text.split(new RegExp(`(${escaped.join('|')})`, 'gi'));
	return <>{parts.map((part, index) => index % 2
		? <mark key={index} className="rounded-[3px] bg-primary-soft px-px text-foreground">{part}</mark>
		: <Fragment key={index}>{part}</Fragment>)}</>;
}

/**
 * Sidebar "Search" palette: titles match instantly from the loaded list, message
 * text is searched by the local server. Only conversations that the sidebar
 * itself lists are shown, so a hit never opens a chat-mode or foreign record.
 */
export function SearchConversationsDialog({ open, onOpenChange, agentId, sessions }: {
	open: boolean;
	onOpenChange: (open: boolean) => void;
	agentId: string | null;
	sessions: SessionView[];
}) {
	const { t, i18n } = useTranslation();
	const navigate = useNavigate();
	const [query, setQuery] = useState('');
	const [hits, setHits] = useState<SessionSearchHit[] | null>(null);
	const [searching, setSearching] = useState(false);
	const [active, setActive] = useState(0);
	// Captured when the palette opens so date groups stay stable while typing.
	const [now, setNow] = useState(0);
	const listRef = useRef<HTMLDivElement>(null);
	const trimmed = query.trim();
	const terms = useMemo(() => trimmed.toLowerCase().split(/\s+/).filter(Boolean), [trimmed]);

	const visible = useMemo(() => sessions
		.filter(view => sessionHistoryKind(view.session.config) === 'work')
		.map(view => ({
			id: view.session.id,
			name: view.session.config.name || t('chat.newConversation'),
			updatedAt: String(view.session.updated_at ?? view.session.created_at ?? ''),
		}))
		.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt)), [sessions, t]);

	useEffect(() => {
		if (open) setNow(Date.now());
		else { setQuery(''); setHits(null); setActive(0); }
	}, [open]);

	// Message text needs the server; wait for a short pause in typing.
	useEffect(() => {
		if (!open || !agentId || !terms.length) { setHits(null); setSearching(false); return; }
		const controller = new AbortController();
		setSearching(true);
		const timer = window.setTimeout(() => {
			sessionApi.search(trimmed, agentId, controller.signal)
				.then(result => { if (!controller.signal.aborted) setHits(result.results); })
				.catch(() => { if (!controller.signal.aborted) setHits([]); })
				.finally(() => { if (!controller.signal.aborted) setSearching(false); });
		}, 160);
		return () => { controller.abort(); window.clearTimeout(timer); };
	}, [open, agentId, trimmed, terms.length]);

	const rows = useMemo<Row[]>(() => {
		if (!terms.length) return visible.slice(0, 60).map(row => ({ ...row, snippet: '' }));
		const known = new Map(visible.map(row => [row.id, row]));
		const byTitle = visible.filter(row => terms.every(term => row.name.toLowerCase().includes(term)));
		const out = new Map<string, Row>(byTitle.map(row => [row.id, { ...row, snippet: '' }]));
		for (const hit of hits ?? []) {
			const row = known.get(hit.id);
			if (!row) continue;
			const snippet = hit.snippet.trim();
			out.set(hit.id, { ...row, snippet: out.get(hit.id)?.snippet || snippet });
		}
		return [...out.values()].sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
	}, [visible, hits, terms]);

	const groups = useMemo<Group[]>(() => {
		const order = ['today', 'yesterday', 'week', 'month', 'older'];
		const map = new Map<string, Row[]>();
		for (const row of rows) {
			const key = groupKey(row.updatedAt, now);
			map.set(key, [...(map.get(key) ?? []), row]);
		}
		return order.filter(key => map.has(key)).map(key => ({ key, rows: map.get(key)! }));
	}, [rows, now]);

	useEffect(() => { setActive(0); }, [trimmed]);
	useEffect(() => {
		listRef.current?.querySelector(`[data-index="${active}"]`)?.scrollIntoView({ block: 'nearest' });
	}, [active]);

	const openRow = (row: Row | undefined) => {
		if (!row || !agentId) return;
		onOpenChange(false);
		navigate(`/chat/${agentId}/${row.id}`);
	};

	const dateFormat = useMemo(() => new Intl.DateTimeFormat(i18n.language, { month: 'short', day: 'numeric' }), [i18n.language]);
	const timeFormat = useMemo(() => new Intl.DateTimeFormat(i18n.language, { hour: '2-digit', minute: '2-digit' }), [i18n.language]);
	const stamp = (value: string) => {
		const time = Date.parse(value);
		if (!Number.isFinite(time)) return '';
		return groupKey(value, now) === 'today' ? timeFormat.format(time) : dateFormat.format(time);
	};

	let index = -1;
	return (
		<DialogPrimitive.Root open={open} onOpenChange={onOpenChange}>
			<DialogPrimitive.Portal>
				<DialogPrimitive.Overlay className="app-no-drag fixed inset-0 z-50 bg-scrim duration-200 data-open:animate-in data-open:fade-in-0 data-closed:animate-out data-closed:fade-out-0" />
				<DialogPrimitive.Content
					data-testid="conversation-search"
					aria-describedby={undefined}
					className="app-no-drag fixed top-[14vh] left-1/2 z-50 flex max-h-[68vh] w-[min(640px,calc(100%-2rem))] -translate-x-1/2 flex-col overflow-hidden rounded-2xl border border-border bg-popover text-popover-foreground shadow-[0_24px_60px_-12px_rgba(0,0,0,0.28)] outline-none data-open:animate-in data-open:fade-in-0 data-open:zoom-in-98 data-closed:animate-out data-closed:fade-out-0"
					onKeyDown={event => {
						if (event.key === 'ArrowDown') { event.preventDefault(); setActive(current => Math.min(rows.length - 1, current + 1)); }
						if (event.key === 'ArrowUp') { event.preventDefault(); setActive(current => Math.max(0, current - 1)); }
						if (event.key === 'Enter' && !event.nativeEvent.isComposing) { event.preventDefault(); openRow(groups.flatMap(group => group.rows)[active]); }
					}}
				>
					<DialogPrimitive.Title className="sr-only">{t('conversationSearch.title')}</DialogPrimitive.Title>
					<div className="flex h-14 shrink-0 items-center gap-3 border-b border-border px-4">
						<Search className="size-[18px] shrink-0 text-muted-foreground" aria-hidden />
						<input
							autoFocus
							value={query}
							onChange={event => setQuery(event.target.value)}
							placeholder={t('conversationSearch.placeholder')}
							aria-label={t('conversationSearch.placeholder')}
							role="combobox"
							aria-expanded
							aria-controls="conversation-search-list"
							aria-activedescendant={rows.length ? `conversation-search-${active}` : undefined}
							className="h-full min-w-0 flex-1 bg-transparent text-[15px] outline-none placeholder:text-muted-foreground"
						/>
						{searching && <Loader2 className="size-4 shrink-0 animate-spin text-muted-foreground" aria-label={t('conversationSearch.searching')} />}
						{query && !searching && (
							<button type="button" onClick={() => setQuery('')} aria-label={t('conversationSearch.clear')}
								className="flex size-6 shrink-0 items-center justify-center rounded-md text-muted-foreground hover:bg-row-hover hover:text-foreground">
								<X className="size-3.5" />
							</button>
						)}
					</div>
					<div ref={listRef} id="conversation-search-list" role="listbox" className="min-h-0 flex-1 overflow-y-auto p-2">
						{groups.length === 0 ? (
							<div className="flex flex-col items-center gap-1 px-6 py-14 text-center">
								<p className="text-sm font-medium">{terms.length ? (searching ? t('conversationSearch.searching') : t('conversationSearch.noResults')) : t('conversationSearch.empty')}</p>
								{terms.length > 0 && !searching && <p className="text-[13px] text-muted-foreground">{t('conversationSearch.noResultsHint')}</p>}
							</div>
						) : groups.map(group => (
							<div key={group.key} role="group" aria-label={t(`conversationSearch.groups.${group.key}`)} className="pb-1">
								<div className="px-3 pt-2.5 pb-1.5 text-xs font-medium text-muted-foreground">{t(`conversationSearch.groups.${group.key}`)}</div>
								{group.rows.map(row => {
									index += 1;
									const current = index;
									return (
										<div
											key={row.id}
											id={`conversation-search-${current}`}
											data-index={current}
											role="option"
											aria-selected={active === current}
											onMouseMove={() => setActive(current)}
											onClick={() => openRow(row)}
											className={cn('flex cursor-pointer items-start gap-3 rounded-lg px-3 py-2.5', active === current && 'bg-row-hover')}
										>
											<MessageSquare className="mt-0.5 size-4 shrink-0 text-muted-foreground" aria-hidden />
											<div className="min-w-0 flex-1">
												<div className="truncate text-sm text-foreground"><Highlight text={row.name} terms={terms} /></div>
												{row.snippet && <div className="mt-0.5 line-clamp-2 text-[13px] leading-5 text-muted-foreground"><Highlight text={row.snippet} terms={terms} /></div>}
											</div>
											<span className="shrink-0 pt-0.5 text-xs text-muted-foreground tabular-nums">{stamp(row.updatedAt)}</span>
										</div>
									);
								})}
							</div>
						))}
					</div>
					<div className="flex h-9 shrink-0 items-center gap-4 border-t border-border px-4 text-xs text-muted-foreground">
						<span className="flex items-center gap-1.5"><Kbd>↑</Kbd><Kbd>↓</Kbd>{t('conversationSearch.navigate')}</span>
						<span className="flex items-center gap-1.5"><Kbd>↵</Kbd>{t('conversationSearch.open')}</span>
						<span className="flex items-center gap-1.5"><Kbd>esc</Kbd>{t('conversationSearch.close')}</span>
					</div>
				</DialogPrimitive.Content>
			</DialogPrimitive.Portal>
		</DialogPrimitive.Root>
	);
}
