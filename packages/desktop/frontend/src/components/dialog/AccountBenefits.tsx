import { lazy, Suspense, useState } from 'react';

import { Button } from '@/components/ui/button';
import { useAccountQuota } from '@/hooks/useAccountQuota';
import { useTranslation } from '@/i18n/useI18n';
import { subscriptionName } from '@/lib/toraSubscriptions';
import { openSettings } from '@/lib/openSettings';

const SponsorsDialog = lazy(async () => ({ default: (await import('./SponsorsDialog')).SponsorsDialog }));

export function AccountBenefits({ onNavigate = openSettings }: {
	onNavigate?: (section: 'quota' | 'subscription') => void;
}) {
	const { t } = useTranslation();
	const [sponsors, setSponsors] = useState<'list' | 'donate' | null>(null);
	const { data } = useAccountQuota();

	return <>
		<section className="space-y-4 rounded-2xl border border-border p-5" data-testid="subscription-quota">
			<div className="flex flex-wrap items-center justify-between gap-3">
				<div>
					<h3 className="font-semibold">{t('subscription.title')}</h3>
					{data && <p className="mt-1 text-sm text-muted-foreground">{subscriptionName(data.subscription)}</p>}
				</div>
				<div className="flex flex-wrap gap-2">
					<Button variant="outline" onClick={() => onNavigate('quota')}>{t('quotaSettings.viewQuota')}</Button>
					<Button variant="outline" onClick={() => onNavigate('subscription')}>{t('subscription.manage')}</Button>
				</div>
			</div>
			<div className="flex flex-wrap gap-2 border-t border-border pt-3">
				<Button variant="ghost" onClick={() => setSponsors('list')}>{t('sponsors.title')}</Button>
				<Button variant="ghost" onClick={() => setSponsors('donate')}>{t('sponsors.donate')}</Button>
			</div>
		</section>
		{sponsors && <Suspense fallback={null}><SponsorsDialog mode={sponsors} onClose={() => setSponsors(null)} /></Suspense>}
	</>;
}
