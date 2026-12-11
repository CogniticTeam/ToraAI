import { lazy, Suspense, useState } from 'react';

import { Button } from '@/components/ui/button';
import { useAccountQuota } from '@/hooks/useAccountQuota';
import { useTranslation } from '@/i18n/useI18n';
import { subscriptionName } from '@/lib/coveySubscriptions';
import { openSettings } from '@/lib/openSettings';

const SponsorsDialog = lazy(async () => ({ default: (await import('./SponsorsDialog')).SponsorsDialog }));

export function AccountBenefits({ onNavigate = openSettings }: {
	onNavigate?: (section: 'quota' | 'subscription') => void;
}) {
	const { t } = useTranslation();
	const [sponsors, setSponsors] = useState<'list' | 'donate' | null>(null);
	const { data } = useAccountQuota();

	return <>
		<section data-testid="subscription-quota">
			<h3 className="mb-2 px-1 text-xs font-medium text-muted-foreground">{t('subscription.title')}</h3>
			<div className="overflow-hidden rounded-xl border border-border bg-card">
				<div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3.5 sm:px-5">
					<div className="min-w-0">
						<div className="text-sm font-medium">{data ? subscriptionName(data.subscription) : <span className="text-muted-foreground">—</span>}</div>
					</div>
					<div className="flex flex-wrap gap-2">
						<Button variant="secondary" size="sm" className="rounded-lg text-xs" onClick={() => onNavigate('quota')}>{t('quotaSettings.viewQuota')}</Button>
						<Button size="sm" className="rounded-lg text-xs" onClick={() => onNavigate('subscription')}>{t('subscription.manage')}</Button>
					</div>
				</div>
				<div className="flex flex-wrap gap-1 border-t border-border px-2 py-1.5 sm:px-3">
					<Button variant="ghost" size="sm" className="rounded-lg text-xs text-muted-foreground" onClick={() => setSponsors('list')}>{t('sponsors.title')}</Button>
					<Button variant="ghost" size="sm" className="rounded-lg text-xs text-muted-foreground" onClick={() => setSponsors('donate')}>{t('sponsors.donate')}</Button>
				</div>
			</div>
		</section>
		{sponsors && <Suspense fallback={null}><SponsorsDialog mode={sponsors} onClose={() => setSponsors(null)} /></Suspense>}
	</>;
}
