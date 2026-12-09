/** Claude-style model menu: numbered models, a thinking-effort submenu and a "more models" submenu. Context uses the model maximum. */
import { Ban, Box, Check, ChevronDown, ChevronRight, Plus, TriangleAlert } from 'lucide-react';
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';

import type { ChatModelConfig, CredentialView, ModelCard } from '@/api';
import { FIRST_RUN_CLOSE_MODEL_EVENT } from '@/components/onboarding/constants';
import { Button } from '@/components/ui/button';
import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover';
import { ProviderIcon } from '@/components/ui/provider-icon';
import { useAvailableModels } from '@/hooks/useAvailableModels';
import { useTranslation } from '@/i18n/useI18n.ts';
import { OPEN_SETTINGS_EVENT } from '@/lib/openSettings';
import { isBuiltinCredential, modelAllowedInMode, modelAvailable, modelRequirementLabel, toChatModel } from '@/lib/tochatModels';
import { cn } from '@/lib/utils';
import { credentialLabel } from '@/utils/common';

/** One row of the flattened picker: a model plus where it came from. */
interface ModelEntry {
	type: string;
	credential: CredentialView;
	model: ModelCard;
}

function thinkingSettings(model: ModelCard | undefined) {
	const properties = model?.parameter_schema?.properties as Record<string, { type?: string; enum?: unknown[]; default?: unknown }> | undefined;
	const declared = properties?.thinkingEffort;
	const supported = new Set(['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max']);
	const levels = Array.isArray(declared?.enum)
		? [...new Set(declared.enum.filter((level): level is string => typeof level === 'string' && supported.has(level)))] : [];
	if (properties?.thinking?.type === 'boolean') {
		if (levels.length) {
			if (!levels.includes('none')) levels.unshift('off');
		} else levels.push('off', 'on');
	}
	const defaultLevel = typeof declared?.default === 'string' && levels.includes(declared.default)
		? declared.default : levels.includes('high') ? 'high' : levels.at(-1) ?? '';
	return { levels, defaultLevel };
}

function thinkingLevelOf(parameters: Record<string, unknown> | undefined, model: ModelCard | undefined): string {
	const { levels, defaultLevel } = thinkingSettings(model);
	if (!levels.length) return '';
	if (parameters?.thinking === false) return levels.find(level => level === 'off' || level === 'none') ?? levels[0];
	const requested = parameters?.thinkingEffort;
	if (typeof requested === 'string' && levels.includes(requested)) return requested;
	if (requested === 'low' && levels.includes('minimal')) return 'minimal';
	if (requested === 'max' || requested === 'xhigh') return levels.at(-1) ?? defaultLevel;
	return defaultLevel;
}

function parametersWithThinking(parameters: Record<string, unknown> | undefined, level: string) {
	const next: Record<string, unknown> = { ...parameters, contextWindow: 'max', thinking: level !== 'off' && level !== 'none' };
	if (level === 'off' || level === 'on') delete next.thinkingEffort;
	else next.thinkingEffort = level;
	return next;
}


/**
 * Provider key for a single model.
 *
 * Credentials are one-per-provider ({@link credential.data.provider}), except
 * the synthesized `cocode-models` credential, which bundles models added
 * through the settings window and carries a per-model map instead. Unknown
 * providers fall through to `custom`, which renders the generic cube.
 */
function providerKeyOf(credential: CredentialView, modelName: string): string {
	if (/gemini/i.test(modelName)) return 'gemini';
	const data = credential.data as Record<string, unknown>;
	const map = data.model_providers as Record<string, unknown> | undefined;
	const mapped = map?.[modelName];
	if (typeof mapped === 'string' && mapped) return mapped;
	const provider = data.provider;
	return typeof provider === 'string' && provider ? provider : 'custom';
}

interface Props extends Omit<React.ComponentPropsWithoutRef<typeof Button>, 'onChange' | 'value'> {
	value?: ChatModelConfig | null;
	/** 输入卡片底部的紧凑文字式触发器。 */
	composer?: boolean;
	/**
	 * Called when the user selects a model, or — when `allowClear` is true —
	 * clears the selection (in which case `null` is emitted).
	 */
	onChange?: (value: ChatModelConfig | null) => void | Promise<void>;
	onAddCredential?: () => void;
	refetchTrigger?: number;
	/** Override the trigger label shown when no model is selected. */
	placeholder?: string;
	/**
	 * When true, append a "clear selection" item to the dropdown that emits
	 * `null` via `onChange`. Used by the fallback selector.
	 */
	allowClear?: boolean;
	/** Override the label of the "clear selection" item. */
	clearLabel?: string;
	includeBuiltin?: boolean;
	builtinMode?: 'tocode' | 'work' | 'chat';
	modelFilter?: (name: string) => boolean;
}

/** How many models sit directly in the menu; the rest live under "More models". */
const PRIMARY_COUNT = 4;

export function LlmSelect({
	value,
	composer = false,
	onChange,
	onAddCredential,
	refetchTrigger,
	placeholder,
	allowClear = false,
	clearLabel,
	includeBuiltin = false,
	builtinMode = 'tocode',
	modelFilter,
	disabled = false,
	className,
	...props
}: Props) {
	const [saving, setSaving] = useState(false);
	const saveLock = useRef(false);
	const locked = disabled || saving;
	const { groups, loading, refetch, builtinQuota, builtinUnavailable, error } = useAvailableModels(false, includeBuiltin);
	const { t } = useTranslation();
	const groupEntries = Object.entries(groups)
		.map(([type, items]) => [type, items.map(item => ({
			...item, models: modelFilter ? item.models.filter(model => modelFilter(model.name)) : item.models,
		})).filter(item => item.models.length > 0)] as const)
		.filter(([, usable]) => usable.length > 0);

	const allEntries: ModelEntry[] = groupEntries.flatMap(([type, usable]) =>
		usable.flatMap(({ credential, models }) => models.map((model) => ({ type, credential, model }))),
	);
	const entries: ModelEntry[] = allEntries.filter(entry => !isBuiltinCredential(entry.credential.id) || modelAllowedInMode(entry.model.name,builtinMode,builtinQuota?.models));
	const hasOptions = entries.length > 0;
	const isSelected = (entry: ModelEntry) => entry.credential.id === value?.credential_id && entry.model.name === value?.model;
	const selectedEntry = entries.find(isSelected);

	// Claude-style menu: the first few models sit in the menu itself, numbered for
	// keyboard picks; the selected model always stays visible there.
	const primary = entries.slice(0, PRIMARY_COUNT);
	const selectedIndex = selectedEntry ? entries.indexOf(selectedEntry) : -1;
	if (selectedIndex >= PRIMARY_COUNT) primary[PRIMARY_COUNT - 1] = entries[selectedIndex];
	const rest = entries.filter(entry => !primary.includes(entry));

	useEffect(() => {
		if (refetchTrigger !== undefined && refetchTrigger > 0) refetch();
	}, [refetchTrigger, refetch]);

	const save = useCallback(async (next: ChatModelConfig | null) => {
		if (disabled || saveLock.current || !onChange) return;
		saveLock.current = true;
		setSaving(true);
		try {
			await onChange(next);
		} catch {
			// The API client reports failures; the parent retains its confirmed value.
		} finally {
			saveLock.current = false;
			setSaving(false);
		}
	}, [disabled, onChange]);

	const entryDisabled = (entry: ModelEntry) => locked || (isBuiltinCredential(entry.credential.id) && (builtinUnavailable || !modelAvailable(entry.model.name,builtinQuota?.models,builtinMode)));
	const entryName = (entry: ModelEntry) => isBuiltinCredential(entry.credential.id) ? toChatModel(entry.model.name,builtinQuota?.models).name : entry.model.name;
	const contextLabel = (size: number) => t('llm-select.contextBadge', { size: size >= 1000000 ? `${Number((size / 1000000).toFixed(3))}M` : `${Math.round(size / 1000)}K` });

	const [popOpen, setPopOpen] = useState(false);
	const [submenu, setSubmenu] = useState<'effort' | 'more' | null>(null);
	const [submenuSide, setSubmenuSide] = useState<'right' | 'left' | 'inline'>('right');
	const menuRef = useRef<HTMLDivElement>(null);

	const selectEntry = (entry: ModelEntry) => {
		if (entryDisabled(entry)) return;
		const parameters = { ...value?.parameters, contextWindow: 'max', contextSize: entry.model.context_size };
		const level = thinkingLevelOf(parameters, entry.model);
		setPopOpen(false);
		if (isSelected(entry)) return;
		void save({
			type: entry.type,
			credential_id: entry.credential.id,
			model: entry.model.name,
			parameters: level ? parametersWithThinking(parameters, level) : parameters,
		});
	};
	const handleSelect = (event: React.MouseEvent<HTMLButtonElement>) => {
		selectEntry(entries[Number(event.currentTarget.dataset.modelIndex)]);
	};

	const displayLabel = value?.model
		? isBuiltinCredential(value.credential_id)
			? (modelAllowedInMode(value.model,builtinMode) ? toChatModel(value.model,builtinQuota?.models).name : t('agentSection.modelUnavailable'))
			: value.model
		: loading
			? t('llm-select.loading')
			: (placeholder ?? t('llm-select.placeholder'));

	const { levels, defaultLevel } = thinkingSettings(selectedEntry?.model);
	const shownLevel = thinkingLevelOf(value?.parameters, selectedEntry?.model);
	const confirmedLevel = value?.parameters?.thinking === false && shownLevel !== 'off' && shownLevel !== 'none' ? '' : shownLevel;
	const levelLabel = (level: string) => t(`llm-select.level.${level === 'none' ? 'off' : level}`);
	const topLevel = levels.at(-1);

	const handleThinking = async (level: string) => {
		setPopOpen(false);
		if (!value || !levels.includes(level) || level === confirmedLevel) return;
		await save({ ...value, parameters: parametersWithThinking(value.parameters, level) });
	};

	// Close on settings / onboarding events, and on any pointer down outside.
	useEffect(() => {
		const closeForSettings = () => setPopOpen(false);
		window.addEventListener(OPEN_SETTINGS_EVENT, closeForSettings);
		window.addEventListener(FIRST_RUN_CLOSE_MODEL_EVENT, closeForSettings);
		return () => {
			window.removeEventListener(OPEN_SETTINGS_EVENT, closeForSettings);
			window.removeEventListener(FIRST_RUN_CLOSE_MODEL_EVENT, closeForSettings);
		};
	}, []);
	useEffect(() => {
		if (!popOpen) return;
		const onDocPointerDown = (e: PointerEvent) => {
			const target = e.target;
			if (target instanceof Element && target.closest('[data-slot="popover-content"],[data-slot="popover-trigger"]')) return;
			setPopOpen(false);
		};
		document.addEventListener('pointerdown', onDocPointerDown, true);
		return () => document.removeEventListener('pointerdown', onDocPointerDown, true);
	}, [popOpen]);
	// Submenus open beside the menu, on whichever side has room.
	useLayoutEffect(() => {
		if (!submenu || !menuRef.current) return;
		const box = menuRef.current.getBoundingClientRect();
		setSubmenuSide(box.right + 300 <= window.innerWidth ? 'right' : box.left >= 300 ? 'left' : 'inline');
	}, [submenu]);
	// Keep the open submenu inside the window: slide it up when it would run past the bottom.
	const submenuRef = useRef<HTMLDivElement>(null);
	useLayoutEffect(() => {
		const element = submenuRef.current;
		if (!element) return;
		element.style.top = '';
		if (submenuSide === 'inline') return;
		const box = element.getBoundingClientRect();
		const overflow = box.bottom - (window.innerHeight - 8);
		if (overflow <= 0) return;
		const lift = Math.min(overflow, box.top - 8);
		element.style.top = `${element.offsetTop - lift}px`;
	}, [submenu, submenuSide, levels.length, rest.length]);

	const onMenuKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
		if (/^[1-9]$/.test(event.key) && !submenu && !(event.target instanceof HTMLInputElement)) {
			const entry = primary[Number(event.key) - 1];
			if (entry) { event.preventDefault(); selectEntry(entry); }
			return;
		}
		if (event.key === 'ArrowLeft' && submenu) { event.preventDefault(); setSubmenu(null); return; }
		if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return;
		const items = [...(menuRef.current?.querySelectorAll<HTMLButtonElement>('[data-menu-item]:not(:disabled)') ?? [])];
		if (!items.length) return;
		event.preventDefault();
		const at = items.indexOf(document.activeElement as HTMLButtonElement);
		const next = event.key === 'ArrowDown' ? (at + 1) % items.length : (at - 1 + items.length) % items.length;
		items[next].focus();
	};

	const itemClass = 'flex h-9 w-full items-center gap-2.5 rounded-lg px-2.5 text-left text-[14px] text-foreground outline-none motion-safe:transition-colors hover:bg-accent focus-visible:bg-accent disabled:cursor-not-allowed disabled:opacity-50';
	const separator = <div role="separator" className="mx-2.5 my-1.5 h-px bg-border" />;
	// Beside the menu where there is room; on a narrow window, inside it below a hairline.
	const submenuClass = submenuSide === 'inline'
		? 'mt-1.5 border-t border-border pt-1.5'
		: cn(
			'absolute -top-1.5 z-10 w-72 rounded-2xl border border-border bg-popover p-1.5 text-popover-foreground shadow-[0_8px_28px_-6px_rgba(0,0,0,0.18),0_2px_6px_rgba(0,0,0,0.06)] dark:shadow-[0_12px_32px_-8px_rgba(0,0,0,0.6)]',
			submenuSide === 'right' ? 'left-full ms-3' : 'right-full me-3',
		);
	const submenuRow = (key: 'effort' | 'more', label: string, trailing?: React.ReactNode) => (
		<button
			type="button"
			data-menu-item
			aria-haspopup="menu"
			aria-expanded={submenu === key}
			onMouseEnter={() => setSubmenu(key)}
			onClick={() => setSubmenu(key)}
			onKeyDown={event => { if (event.key === 'ArrowRight' || event.key === 'Enter') { event.preventDefault(); setSubmenu(key); } }}
			className={cn(itemClass, submenu === key && 'bg-accent')}
		>
			<span className="min-w-0 flex-1 truncate">{label}</span>
			{trailing && <span className="shrink-0 text-[13px] text-muted-foreground">{trailing}</span>}
			<ChevronRight className="size-4 shrink-0 text-muted-foreground" />
		</button>
	);
	const modelRow = (entry: ModelEntry, shortcut?: number) => {
		const selected = isSelected(entry);
		return (
			<button
				key={`${entry.credential.id}:${entry.model.name}`}
				type="button"
				data-menu-item
				data-model-index={entries.indexOf(entry)}
				title={contextLabel(entry.model.context_size)}
				aria-current={selected || undefined}
				onMouseEnter={shortcut ? () => setSubmenu(null) : undefined}
				onClick={handleSelect}
				disabled={entryDisabled(entry)}
				className={itemClass}
			>
				{!composer && <ProviderIcon keyName={providerKeyOf(entry.credential, entry.model.name)} size="size-4" fallback={<Box className="size-3.5 shrink-0 text-muted-foreground" />} />}
				<span className="min-w-0 flex-1 truncate">{entryName(entry)}</span>
				{isBuiltinCredential(entry.credential.id) && <span className="shrink-0 text-[11px] text-muted-foreground">{modelRequirementLabel(entry.model.name,builtinQuota?.models,t,builtinMode)}</span>}
				{selected
					? <Check className="size-[18px] shrink-0 text-(--toggle)" />
					: shortcut ? <span aria-hidden="true" className="w-[18px] shrink-0 text-center text-[13px] tabular-nums text-muted-foreground">{shortcut}</span> : null}
			</button>
		);
	};

	return (
		<Popover open={popOpen} onOpenChange={open => { setPopOpen(open); setSubmenu(null); if (open && (builtinUnavailable || error)) refetch(); }}>
			<PopoverTrigger asChild>
				<Button
					variant="ghost"
					size="sm"
					className={cn(
						'gap-1.5 rounded-lg font-normal',
						composer ? 'h-7 max-w-60 border-0 bg-transparent px-2 text-[13px] text-foreground hover:bg-accent aria-expanded:bg-accent' : 'border border-transparent hover:border-border hover:bg-transparent',
						className,
					)}
					{...props}
					disabled={locked}
				>
					{!composer && <ProviderIcon
						keyName={selectedEntry ? providerKeyOf(selectedEntry.credential, selectedEntry.model.name) : 'custom'}
						size="size-4"
						fallback={<Box className="size-3.5 shrink-0 text-muted-foreground" />}
					/>}
					<span className={cn('truncate', composer ? 'max-w-40' : 'max-w-56')}>{displayLabel}</span>
					{value?.model && confirmedLevel && <span className="shrink-0 text-muted-foreground">{levelLabel(confirmedLevel)}</span>}
					{!composer && <ChevronDown className="size-3.5 text-muted-foreground" />}
				</Button>
			</PopoverTrigger>
			<PopoverContent
				align={composer ? 'end' : 'start'}
				sideOffset={6}
				className="w-64 max-w-[calc(100vw-16px)] gap-0 overflow-visible rounded-2xl p-1.5"
				data-testid="model-picker"
				onKeyDown={onMenuKeyDown}
			>
				<div ref={menuRef} role="menu" aria-label={t('llm-select.placeholder')} className="relative">
					{!loading && !hasOptions ? (
						<div className="px-2.5 py-3 text-sm text-muted-foreground">
							<p className="font-medium text-foreground">{t('llm-select.empty.title')}</p>
							<p className="mt-1 text-xs">{t('llm-select.empty.description')}</p>
						</div>
					) : primary.map((entry, index) => modelRow(entry, index + 1))}

					{hasOptions && <>
						{separator}
						{submenuRow('effort', t('llm-select.thinking'), confirmedLevel ? levelLabel(confirmedLevel) : undefined)}
					</>}
					{(rest.length > 0 || allowClear) && <>
						{separator}
						{submenuRow('more', t('llm-select.moreModels'))}
					</>}

					{separator}
					{(error || builtinUnavailable) && <div className="px-2.5 py-2 text-xs text-muted-foreground">
						<p>{t('applicationModes.connectError')}</p><button type="button" className="mt-1 text-foreground underline" onClick={refetch}>{t('error.retry')}</button>
					</div>}
					<button
						type="button"
						data-menu-item
						id={props.id === 'tour-llm-select' ? 'tour-add-model' : undefined}
						onMouseEnter={() => setSubmenu(null)}
						onClick={() => { setPopOpen(false); onAddCredential?.(); }}
						className={cn(itemClass, 'text-muted-foreground hover:text-foreground')}
					>
						<Plus className="size-4" />
						<span>{t('llm-select.addCredential')}</span>
					</button>

					{submenu === 'effort' && (
						<div role="menu" aria-label={t('llm-select.thinking')} data-testid="reasoning-effort" ref={submenuRef} className={cn(submenuClass, 'max-h-[calc(100vh-1rem)] overflow-y-auto')}>
							{levels.length > 0 ? <>
								<p className="px-2.5 pb-1.5 pt-1 text-[13px] leading-5 text-muted-foreground">{t('llm-select.thinkingHint')}</p>
								{levels.map(level => (
									<button
										key={level}
										type="button"
										data-menu-item
										data-testid="reasoning-effort-tick"
										data-effort={level}
										aria-pressed={confirmedLevel === level}
										disabled={locked}
										onClick={() => void handleThinking(level)}
										className={itemClass}
									>
										<span>{levelLabel(level)}</span>
										{level === defaultLevel && levels.length > 2 && <span className="rounded-md bg-foreground/[0.07] px-1.5 py-0.5 text-[11px] text-muted-foreground">{t('llm-select.recommended')}</span>}
										{level === topLevel && (level === 'max' || level === 'xhigh') && <span className="inline-flex items-center gap-1 rounded-md bg-amber-500/12 px-1.5 py-0.5 text-[11px] text-amber-700 dark:text-amber-400"><TriangleAlert className="size-3" />{t('llm-select.moreUsage')}</span>}
										<span className="flex-1" />
										{confirmedLevel === level && <Check className="size-[18px] shrink-0 text-(--toggle)" />}
									</button>
								))}
							</> : <p className="px-2.5 py-2 text-[13px] leading-5 text-muted-foreground" data-testid="thinking-unavailable">{t('llm-select.thinkingUnavailable')}</p>}
						</div>
					)}
					{submenu === 'more' && (
						<div role="menu" aria-label={t('llm-select.moreModels')} ref={submenuRef} className={cn(submenuClass, 'max-h-[min(26rem,calc(100vh-2rem))] overflow-y-auto')}>
							{rest.map((entry, index) => (
								<div key={`${entry.credential.id}:${entry.model.name}`}>
									{(index === 0 || rest[index - 1].credential.id !== entry.credential.id) && (
										<div className="px-2.5 pb-1 pt-2 text-[12px] text-muted-foreground first:pt-1">
											{isBuiltinCredential(entry.credential.id) ? t('llm-select.builtinModels') : credentialLabel(entry.credential, t('common.toraModels'))}
										</div>
									)}
									{modelRow(entry)}
								</div>
							))}
							{allowClear && <>
								{rest.length > 0 && separator}
								<button type="button" data-menu-item onClick={() => { setPopOpen(false); void save(null); }} disabled={locked || !value} className={cn(itemClass, 'text-muted-foreground')}>
									<Ban className="size-4" />
									<span>{clearLabel ?? t('llm-select.clear')}</span>
								</button>
							</>}
						</div>
					)}
				</div>
			</PopoverContent>
		</Popover>
	);
}
