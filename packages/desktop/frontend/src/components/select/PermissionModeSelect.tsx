import { ChevronDown, UserRoundKey } from 'lucide-react';
import { useEffect, useState } from 'react';

import type { PermissionMode } from '@/api/types';
import { FIRST_RUN_CLOSE_PERMISSION_EVENT, FIRST_RUN_PERMISSION_CLOSED_EVENT, FIRST_RUN_PERMISSION_OPENED_EVENT } from '@/components/onboarding/constants';
import { Button } from '@/components/ui/button';
import {
	DropdownMenu,
	DropdownMenuContent,
	DropdownMenuRadioGroup,
	DropdownMenuRadioItem,
	DropdownMenuTrigger,
} from '@/components/ui/dropdown-menu';
import { useTranslation } from '@/i18n/useI18n.ts';
import { requestPanel } from '@/lib/openPanel.ts';
import { cn } from '@/lib/utils.ts';

const PERMISSION_MODES = [
	{
		value: 'default',
		labelKey: 'permission-mode.default',
		descKey: 'permission-mode.default-desc',
	},
	{
		value: 'accept_edits',
		labelKey: 'permission-mode.accept_edits',
		descKey: 'permission-mode.accept_edits-desc',
	},
	{
		value: 'bypass',
		labelKey: 'permission-mode.bypass',
		descKey: 'permission-mode.bypass-desc',
	},
] as const;

type SelectableMode = typeof PERMISSION_MODES[number]['value'];

interface Props extends Omit<React.ComponentPropsWithoutRef<typeof Button>, 'onChange' | 'value'> {
	className?: string;
	composer?: boolean;
	value?: PermissionMode;
	disabled?: boolean;
	/** 菜单头部显示「了解更多」，点击打开权限规则面板（聊天页用；表单里不传） */
	learnMore?: boolean;
	onChange?: (value: SelectableMode) => void;
}

export function PermissionModeSelect({
	className,
	composer = false,
	value,
	disabled,
	learnMore,
	onChange,
	...props
}: Props) {
	const { t } = useTranslation();
	const [open, setOpen] = useState(false);
	useEffect(() => {
		const close = () => setOpen(false);
		window.addEventListener(FIRST_RUN_CLOSE_PERMISSION_EVENT, close);
		return () => window.removeEventListener(FIRST_RUN_CLOSE_PERMISSION_EVENT, close);
	}, []);

	const selectedMode = PERMISSION_MODES.find((mode) => mode.value === value);
	const displayLabel = selectedMode
		? t(selectedMode.labelKey)
		: t(value === 'explore' ? 'permission-mode.explore'
			: value === 'dont_ask' ? 'permission-mode.dont_ask' : 'permission-mode.placeholder');

	return (
		<DropdownMenu modal={false} open={open} onOpenChange={(next) => {
			setOpen(next);
			window.dispatchEvent(new Event(next ? FIRST_RUN_PERMISSION_OPENED_EVENT : FIRST_RUN_PERMISSION_CLOSED_EVENT));
		}}>
			<DropdownMenuTrigger asChild>
				<Button
					variant={composer ? 'ghost' : 'outline'}
					size="sm"
					className={cn(
						'justify-between gap-1 font-normal',
						composer && 'h-7 rounded-lg border-0 bg-transparent px-2 text-[13px] text-foreground hover:bg-accent aria-expanded:bg-accent',
						composer && value === 'bypass' && 'text-orange-600 hover:text-orange-600 dark:text-orange-400 dark:hover:text-orange-400',
						className,
					)}
					disabled={disabled}
					tooltip={t('permission-mode.trigger-tooltip')}
					{...props}
				>
					{composer
						? <span className="truncate">{displayLabel}</span>
						: <div className="flex flex-row items-center gap-x-2">
							<UserRoundKey className="size-4" />
							<span className="truncate">{displayLabel}</span>
						</div>}
					{!composer && <ChevronDown className="size-3.5 text-muted-foreground" />}
				</Button>
			</DropdownMenuTrigger>
			<DropdownMenuContent align={composer ? 'end' : 'start'} sideOffset={6} className="w-80! rounded-2xl! p-1.5">
				<div className="flex items-center justify-between px-2.5 pb-1 pt-1.5">
					<span className="text-[13px] text-muted-foreground">{t('permission-mode.panel-title')}</span>
					{learnMore && (
						<button
							type="button"
							className="text-xs text-muted-foreground underline-offset-2 transition-colors hover:text-foreground hover:underline"
							onClick={() => {
								setOpen(false);
								requestPanel('permission');
							}}
						>
							{t('permission-mode.learn-more')}
						</button>
					)}
				</div>
				<DropdownMenuRadioGroup
					value={selectedMode?.value ?? ''}
					onValueChange={(value) => {
						const mode = PERMISSION_MODES.find((item) => item.value === value);
						if (mode) onChange?.(mode.value);
					}}
				>
					{PERMISSION_MODES.map((mode) => (
						<DropdownMenuRadioItem
							key={mode.value}
							value={mode.value}
							className="items-start! rounded-lg! py-2! pl-2.5! pr-9! focus:bg-accent! [&_[data-slot=dropdown-menu-radio-item-indicator]]:top-2.5 [&_[data-slot=dropdown-menu-radio-item-indicator]_svg]:size-[18px]! [&_[data-slot=dropdown-menu-radio-item-indicator]_svg]:text-(--toggle)"
						>
							<span className="flex min-w-0 flex-col gap-0.5">
								<span className={cn('text-sm leading-5', mode.value === 'bypass' && 'text-orange-600 dark:text-orange-400')}>{t(mode.labelKey)}</span>
								<span className="text-[12.5px] leading-[18px] text-muted-foreground">{t(mode.descKey)}</span>
							</span>
						</DropdownMenuRadioItem>
					))}
				</DropdownMenuRadioGroup>
			</DropdownMenuContent>
		</DropdownMenu>
	);
}
