import { Button } from '@/components/ui/button';
import { useAccountQuota } from '@/hooks/useAccountQuota';
import { useTranslation } from '@/i18n/useI18n';
import { subscriptionName, subscriptionTiers } from '@/lib/coveySubscriptions';

export function SubscriptionSection({ onViewQuota }: { onViewQuota: () => void }) {
	const { t, i18n } = useTranslation();
	const { data } = useAccountQuota();
	const price = new Intl.NumberFormat(i18n.language, { style: 'currency', currency: 'USD', currencyDisplay: 'narrowSymbol' });
	const number = new Intl.NumberFormat(i18n.language);
	const windows = ['fiveHour', 'week'] as const;

	return (
		<section className="space-y-5" data-testid="subscription-page">
			<header>
				<h3 className="text-lg font-semibold">{t('subscription.pageTitle')}</h3>
			</header>
			<div className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-border p-4">
				<div className="space-y-1">
					<h4 className="font-medium">{t('subscription.appStoreOnly')}</h4>
					<p className="text-sm text-muted-foreground">{t('subscription.appStoreAccount')}</p>
				</div>
				<Button variant="outline" onClick={onViewQuota}>{t('quotaSettings.viewQuota')}</Button>
			</div>
			{data && <p className="text-sm text-muted-foreground">{t('quotaSettings.currentPlan')} <strong className="text-foreground">{subscriptionName(data.subscription)}</strong></p>}
			<div className="overflow-x-auto rounded-xl border border-border">
				<table className="w-full min-w-96 text-left text-sm">
					<thead className="bg-muted/50 text-muted-foreground">
						<tr>
							<th scope="col" className="px-4 py-3 font-medium">{t('subscription.plan')}</th>
							<th scope="col" className="px-4 py-3 font-medium">{t('subscription.usStorePrice')}</th>
							<th scope="col" className="px-4 py-3 font-medium">{t('quotaSettings.allowance')}</th>
						</tr>
					</thead>
					<tbody className="divide-y divide-border">
						{subscriptionTiers.map(tier => (
							<tr key={tier.id}>
								<th scope="row" className="px-4 py-3 align-top font-medium">{tier.name}</th>
								<td className="px-4 py-3 align-top tabular-nums">
									<div>{price.format(tier.monthlyUSD)}{tier.monthlyUSD > 0 && t('subscription.perMonth')}</div>
									{tier.yearlyUSD && <div className="mt-1 text-muted-foreground">{price.format(tier.yearlyUSD)}{t('subscription.perYear')}</div>}
								</td>
								<td className="px-4 py-3 align-top">
									{tier.workLimits ? windows.map(key => {
										const limit = tier.workLimits?.[key];
										return limit ? <div className="leading-6" key={key}>{t(`subscription.${key}`)} · <span className="whitespace-nowrap tabular-nums">{number.format(limit)} Credits</span></div> : null;
									}) : <span className="text-muted-foreground">—</span>}
								</td>
							</tr>
						))}
					</tbody>
				</table>
			</div>
			<p className="text-xs text-muted-foreground">{t('subscription.localPricing')}</p>
		</section>
	);
}
