/** Claude-style context meter: a small ring under the composer that fills as the conversation uses up the model's context window. */
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip';
import { useTranslation } from '@/i18n/useI18n.ts';
import { cn } from '@/lib/utils';

const RADIUS = 6.5;
const CIRCUMFERENCE = 2 * Math.PI * RADIUS;

function compact(tokens: number): string {
	if (tokens >= 1_000_000) return `${Number((tokens / 1_000_000).toFixed(2))}M`;
	if (tokens >= 1000) return `${Number((tokens / 1000).toFixed(1))}K`;
	return String(tokens);
}

interface Props {
	/** Tokens the last model call carried (prompt plus reply); empty before the first reply. */
	used?: number | null;
	/** The selected model's context window, when known. */
	total?: number | null;
	className?: string;
}

export function ContextRing({ used, total, className }: Props) {
	const { t } = useTranslation();
	const ratio = used && total ? Math.min(1, used / total) : 0;
	const percent = Math.round(ratio * 100);
	const label = !used
		? t('chat.contextUsageEmpty')
		: total
			? t('chat.contextUsage', { used: compact(used), total: compact(total), percent })
			: t('chat.contextUsageNoLimit', { used: compact(used) });
	const tone = ratio >= 0.9 ? 'text-destructive' : ratio >= 0.75 ? 'text-amber-500' : 'text-(--toggle)';

	return (
		<Tooltip>
			<TooltipTrigger asChild>
				<span
					role="img"
					tabIndex={0}
					aria-label={label}
					data-testid="context-ring"
					data-percent={percent}
					className={cn('inline-flex size-7 shrink-0 items-center justify-center rounded-lg text-muted-foreground outline-none hover:bg-accent focus-visible:bg-accent', className)}
				>
					<svg viewBox="0 0 16 16" className="size-4 -rotate-90" aria-hidden>
						<circle cx="8" cy="8" r={RADIUS} fill="none" stroke="currentColor" strokeOpacity={0.3} strokeWidth="2" />
						{ratio > 0 && (
							<circle
								cx="8"
								cy="8"
								r={RADIUS}
								fill="none"
								stroke="currentColor"
								strokeWidth="2"
								strokeLinecap="round"
								strokeDasharray={`${Math.max(ratio * CIRCUMFERENCE, 1.5)} ${CIRCUMFERENCE}`}
								className={cn('motion-safe:transition-[stroke-dasharray] motion-safe:duration-500', tone)}
							/>
						)}
					</svg>
				</span>
			</TooltipTrigger>
			<TooltipContent>{label}</TooltipContent>
		</Tooltip>
	);
}
