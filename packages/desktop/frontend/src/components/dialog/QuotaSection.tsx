import { RefreshCw } from 'lucide-react';
import { useRef, useState } from 'react';

import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { QuotaRequestError, type QuotaOverview, useAccountQuota } from '@/hooks/useAccountQuota';
import { useTranslation } from '@/i18n/useI18n';
import { subscriptionName } from '@/lib/coveySubscriptions';

function ResetCards({ quota, ready, formatDate, reset, reload }: {
	quota: QuotaOverview;
	ready: boolean;
	formatDate: (value: number) => string;
	reset: (cardId: string) => Promise<void>;
	reload: () => void;
}) {
	const { t } = useTranslation();
	const [selection, setSelection] = useState<string | null>(null);
	const [pending, setPending] = useState(false);
	const [feedback, setFeedback] = useState<{ key: string; error: boolean }>();
	const inFlight = useRef(false);
	const cards = quota.cards.filter(card => card.status === 'available');

	async function confirm() {
		if (!selection || !ready || inFlight.current) return;
		inFlight.current = true;
		setPending(true);
		setFeedback(undefined);
		try {
			await reset(selection);
			setFeedback({ key: 'quotaSettings.resetSuccess', error: false });
		} catch (error) {
			const code = error instanceof QuotaRequestError ? error.code : undefined;
			const key = code === 'busy' ? 'quotaSettings.busy'
				: code === 'card_unavailable' ? 'quotaSettings.cardUnavailable'
				: 'quotaSettings.resetFailed';
			setFeedback({ key, error: true });
			reload();
		} finally {
			setSelection(null);
			setPending(false);
			inFlight.current = false;
		}
	}

	return (
		<section className="space-y-3 rounded-xl border border-border p-4" aria-labelledby="quota-reset-cards">
			<div className="flex items-center justify-between gap-2">
				<h4 id="quota-reset-cards" className="font-medium">{t('quotaSettings.resetCards')}</h4>
				<span className="text-sm tabular-nums text-muted-foreground">{t('quotaSettings.cardCount', { count: quota.availableCards })}</span>
			</div>
			{feedback && <p role={feedback.error ? 'alert' : 'status'} className={feedback.error ? 'text-sm text-destructive' : 'text-sm text-muted-foreground'}>{t(feedback.key)}</p>}
			{cards.length === 0 ? (
				<p className="text-sm text-muted-foreground">{t('quotaSettings.noCards')}</p>
			) : (
				<ul className="max-h-64 divide-y divide-border overflow-y-auto">
					{cards.map(card => (
						<li key={card.id} className="flex flex-wrap items-center justify-between gap-2 py-2">
							<span className="text-sm text-muted-foreground">{t('quotaSettings.cardExpires', { time: formatDate(card.expires_at) })}</span>
							<Button size="sm" variant="outline" disabled={!ready || pending} onClick={() => {
								setFeedback(undefined);
								setSelection(card.id);
							}}>{t('quotaSettings.use')}</Button>
						</li>
					))}
				</ul>
			)}
			{quota.history.length > 0 && <details className="border-t border-border pt-3 text-sm">
				<summary className="cursor-pointer font-medium">{t('quotaSettings.history')}</summary>
				<ul className="mt-2 max-h-48 space-y-2 overflow-y-auto text-muted-foreground">
					{quota.history.map(entry => (
						<li className="flex flex-wrap items-center justify-between gap-2" key={entry.id}>
							<span>{t(entry.card_id ? 'quotaSettings.cardResetRecord' : 'quotaSettings.adminResetRecord')}</span>
							<time dateTime={new Date(entry.created_at).toISOString()}>{formatDate(entry.created_at)}</time>
						</li>
					))}
				</ul>
			</details>}
			<Dialog open={selection !== null} onOpenChange={open => { if (!open && !pending) setSelection(null); }}>
				<DialogContent showCloseButton={!pending}>
					<DialogHeader>
						<DialogTitle>{t('quotaSettings.use')}</DialogTitle>
						<DialogDescription>{t('quotaSettings.resetConfirmation')}</DialogDescription>
					</DialogHeader>
					<DialogFooter>
						<Button variant="outline" disabled={pending} onClick={() => setSelection(null)}>{t('common.cancel')}</Button>
						<Button disabled={!ready || pending} onClick={() => void confirm()}>{t('quotaSettings.confirmReset')}</Button>
					</DialogFooter>
				</DialogContent>
			</Dialog>
		</section>
	);
}

export function QuotaSection({ onViewPlans }: { onViewPlans: () => void }) {
	const { t, i18n } = useTranslation();
	const account = useAccountQuota();
	const quota = account.data;
	const dates = new Intl.DateTimeFormat(i18n.language, { dateStyle: 'medium', timeStyle: 'short' });
	const number = new Intl.NumberFormat(i18n.language, { maximumFractionDigits: 2 });
	const refresh = () => void account.refetch();

	return (
		<section className="space-y-5" data-testid="quota-page">
			<header className="flex flex-wrap items-center justify-between gap-3">
				<h3 className="text-lg font-semibold">{t('quotaSettings.title')}</h3>
				<div className="flex flex-wrap items-center gap-2">
					<Button variant="outline" disabled={!account.signedIn || account.isFetching} onClick={refresh}>
						<RefreshCw className={account.isFetching ? 'animate-spin' : ''} />
						{t('quotaSettings.refresh')}
					</Button>
					<Button variant="outline" onClick={onViewPlans}>{t('quotaSettings.viewPlans')}</Button>
				</div>
			</header>
			{!account.signedIn && <p role="status" className="text-sm text-muted-foreground">{t('quotaSettings.signIn')}</p>}
			{account.signedIn && account.isPending && <p role="status" className="text-sm text-muted-foreground">{t('applicationModes.quotaLoading')}</p>}
			{account.isError && <p role="alert" className="rounded-xl border border-border p-3 text-sm text-muted-foreground">{t('quotaSettings.loadFailed')}</p>}
			{quota && <>
				<div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-border p-4">
					<div>
						<p className="text-sm text-muted-foreground">{t('quotaSettings.currentPlan')}</p>
						<p className="mt-1 text-xl font-semibold">{subscriptionName(quota.subscription)}</p>
					</div>
					{quota.subscription && <p className="text-sm text-muted-foreground">{t('subscription.expires', { time: dates.format(new Date(quota.subscription.expiresAt)) })}</p>}
				</div>
				<section className="space-y-4 rounded-xl border border-border p-4" aria-labelledby="quota-usage">
					<div className="space-y-1">
						<h4 id="quota-usage" className="font-medium">{t('quotaSettings.usage')}</h4>
						<p className="text-sm text-muted-foreground">{t('quotaSettings.sharedWork')}</p>
					</div>
					{quota.windows.length === 0 && <p className="text-sm text-muted-foreground">{t(quota.workAllowed ? 'quotaSettings.emptyUsage' : 'subscription.workRequiresPro')}</p>}
					{quota.windows.map(window => (
						<div key={window.key} className="space-y-1.5">
							<div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1 text-sm">
								<span id={`quota-window-${window.key}`}>{t(`subscription.${window.key}`)}</span>
								<span className="tabular-nums">{t('quotaSettings.remainingPercent', { value: number.format(Math.floor(window.remainingPercent)) })}</span>
							</div>
							<progress aria-labelledby={`quota-window-${window.key}`} value={window.remainingPercent} max={100} className="block h-2 w-full appearance-none overflow-hidden rounded-full bg-muted [&::-webkit-progress-bar]:bg-transparent [&::-webkit-progress-value]:rounded-full [&::-webkit-progress-value]:bg-primary [&::-moz-progress-bar]:rounded-full [&::-moz-progress-bar]:bg-primary" />
							<div className="flex flex-wrap justify-between gap-x-3 gap-y-1 text-xs text-muted-foreground">
								{typeof window.availableCredits === 'number' && typeof window.limitCredits === 'number' && (
									<span>{t('quotaSettings.creditBalance', { available: number.format(window.availableCredits), limit: number.format(window.limitCredits) })}</span>
								)}
								{window.resetAt && <span>{t('subscription.nextRelease', { time: dates.format(new Date(window.resetAt)) })}</span>}
							</div>
						</div>
					))}
					<p className="text-xs text-muted-foreground">{t('subscription.chatFree')}</p>
				</section>
				<ResetCards
					key={account.accountVersion}
					quota={quota}
					ready={quota.workAllowed && quota.windows.length > 0 && !account.isError}
					formatDate={value => dates.format(value)}
					reset={account.resetWithCard}
					reload={refresh}
				/>
			</>}
		</section>
	);
}
