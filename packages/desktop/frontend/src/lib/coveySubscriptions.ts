import bundledPlans from '../../../../../ios/Covey/Resources/CoveySubscriptionPlans.json';
import type { AgentQuota } from '@/lib/tochatModels';

type SubscriptionTier = {
	id: string;
	name: string;
	monthlyUSD: number;
	yearlyUSD?: number;
	workLimits?: Partial<Record<'fiveHour' | 'week', number>>;
};

export const subscriptionTiers: readonly SubscriptionTier[] = bundledPlans;

export function subscriptionName(subscription: AgentQuota['subscription']) {
	if (!subscription) return 'Free';
	return subscriptionTiers.find(tier => tier.id === subscription.planId)?.name
		?? subscription.name ?? subscription.planId;
}
