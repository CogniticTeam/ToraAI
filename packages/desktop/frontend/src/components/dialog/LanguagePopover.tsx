import { ChevronDown, Search } from 'lucide-react';
import { useMemo, useRef, useState } from 'react';

import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover';
import { followSystemLanguage, isFollowingSystemLanguage, LANGUAGE_OPTIONS, normalizeLanguage, setAppLanguage } from '@/i18n';
import { useTranslation } from '@/i18n/useI18n';
import { cn } from '@/lib/utils';

const AUTO = 'auto';
const order = ['zh', 'zh-HK', 'zh-TW', 'en-GB', 'en-US'];

/**
 * A compact language picker: a pill showing the current language that opens a searchable list,
 * with "Auto-detect" (follow the system language) first.
 */
export function LanguagePopover({ className, align = 'end', side = 'bottom' }: {
	className?: string;
	align?: 'start' | 'center' | 'end';
	side?: 'top' | 'bottom';
}) {
	const { i18n, t } = useTranslation();
	const [open, setOpen] = useState(false);
	const [search, setSearch] = useState('');
	const [busy, setBusy] = useState(false);
	const [failed, setFailed] = useState(false);
	const input = useRef<HTMLInputElement>(null);
	const language = normalizeLanguage(i18n.language) ?? 'en-US';
	const current = isFollowingSystemLanguage() ? AUTO : language;
	const currentName = LANGUAGE_OPTIONS.find(option => option.value === language)?.nativeName ?? language;

	const options = useMemo(() => {
		const query = search.trim().normalize('NFKC').toLocaleLowerCase();
		const languages = [...LANGUAGE_OPTIONS]
			.sort((a, b) => (order.indexOf(a.value) < 0 ? order.length : order.indexOf(a.value)) - (order.indexOf(b.value) < 0 ? order.length : order.indexOf(b.value)))
			.filter(option => `${option.value} ${option.nativeName} ${option.englishName} ${option.chineseName} ${option.aliases}`
				.normalize('NFKC').toLocaleLowerCase().includes(query))
			.map(option => ({ value: option.value as string, name: option.nativeName as string }));
		const auto = t('languageDialog.auto');
		const autoMatches = !query || `${auto} auto system 自动 自動`.toLocaleLowerCase().includes(query);
		return autoMatches ? [{ value: AUTO, name: auto }, ...languages] : languages;
	}, [search, t]);

	const select = async (value: string) => {
		if (busy) return;
		setBusy(true);
		setFailed(false);
		try {
			if (value === AUTO) await followSystemLanguage();
			else await setAppLanguage(value);
			setOpen(false);
		} catch {
			setFailed(true);
		} finally {
			setBusy(false);
		}
	};

	return <Popover open={open} onOpenChange={next => { setOpen(next); if (next) { setSearch(''); setFailed(false); } }}>
		<PopoverTrigger asChild>
			<button type="button" aria-label={t('languageDialog.title')}
				className={cn('app-no-drag inline-flex h-8 items-center gap-1.5 rounded-xl border border-border bg-background px-3 text-sm text-foreground transition-colors hover:bg-muted/60 data-[state=open]:bg-muted/60', className)}>
				<span>{currentName}</span>
				<ChevronDown className="size-4 text-muted-foreground" aria-hidden="true" />
			</button>
		</PopoverTrigger>
		<PopoverContent align={align} side={side} sideOffset={8}
			className="z-[120] w-60 gap-1 rounded-2xl p-1.5"
			onOpenAutoFocus={event => { event.preventDefault(); input.current?.focus(); }}>
			<label className="flex items-center gap-2 px-2.5 py-2">
				<Search className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />
				<input ref={input} type="search" autoComplete="off" spellCheck={false} value={search}
					onChange={event => setSearch(event.target.value)}
					onKeyDown={event => { if (event.key === 'Enter' && options[0]) { event.preventDefault(); void select(options[0].value); } }}
					placeholder={t('languageDialog.search')} aria-label={t('languageDialog.search')}
					className="w-full min-w-0 bg-transparent text-[15px] text-foreground outline-none placeholder:text-muted-foreground [&::-webkit-search-cancel-button]:hidden" />
			</label>
			<div role="listbox" aria-label={t('languageDialog.title')} aria-busy={busy} className="max-h-80 overflow-y-auto">
				{options.map(option => <button key={option.value} type="button" role="option"
					aria-selected={current === option.value} disabled={busy}
					lang={option.value === AUTO ? undefined : option.value}
					onClick={() => void select(option.value)}
					className={cn('flex w-full items-center rounded-lg px-2.5 py-2 text-start text-[15px] leading-6 transition-colors hover:bg-muted focus-visible:bg-muted focus-visible:outline-none disabled:cursor-wait',
						current === option.value ? 'font-medium text-foreground' : 'text-foreground/85')}>
					{option.name}
				</button>)}
				{!options.length && <p role="status" className="px-2.5 py-2 text-sm text-muted-foreground">{t('languageDialog.noResults')}</p>}
			</div>
			{failed && <p role="alert" className="px-2.5 pb-1.5 text-sm text-destructive">{t('languageDialog.switchError')}</p>}
		</PopoverContent>
	</Popover>;
}
