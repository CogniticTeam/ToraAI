import { AnimatePresence, motion } from 'framer-motion';
import { ArrowUpRight, X } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';

import { SubscriptionCelebrationArtwork } from './SubscriptionCelebrationArtwork';
import { PLAN_RANKS } from '../../../../../core/src/model-access.js';
import { useAccountPresence, type AccountSubscriptionStatus } from '@/components/auth/AccountPresence';
import { useMotionSettings } from '@/hooks/useMotionSettings';
import { useTranslation } from '@/i18n/useI18n';
import { subscriptionTiers } from '@/lib/coveySubscriptions';
import { openSettings } from '@/lib/openSettings';
import './subscription-celebration.css';

type Summary = Pick<AccountSubscriptionStatus, 'planId' | 'source'>;

function previousSummary(key: string, fallback: Summary | undefined): Summary | undefined {
	try {
		const saved = JSON.parse(localStorage.getItem(key) || 'null');
		if (saved && (saved.planId === null || typeof saved.planId === 'string')) return saved;
	} catch { /* Private sessions still keep a baseline while the app stays open. */ }
	return fallback;
}

function hasActivated(next: Summary, previous?: Summary) {
	if (!previous || !next.planId || next.source !== 'app-store') return false;
	if (previous.planId === next.planId && previous.source === next.source) return false;
	const currentRank = PLAN_RANKS[next.planId] ?? 0;
	return currentRank > 0 && currentRank >= (PLAN_RANKS[previous.planId ?? ''] ?? 0);
}

function AccountSubscriptionCelebration({ accountKey, planId, source }: AccountSubscriptionStatus) {
	const { t } = useTranslation();
	const { effective } = useMotionSettings();
	const lastObserved = useRef<Summary>(undefined);
	const [celebration, setCelebration] = useState<{ plan: string; id: string } | null>(null);
	const reduced = effective === 'off';

	useEffect(() => {
		const key = 'tora.subscription.observed:' + accountKey;
		const next = { planId, source };
		const previous = previousSummary(key, lastObserved.current);
		lastObserved.current = next;
		try { localStorage.setItem(key, JSON.stringify(next)); } catch { /* In-memory baseline remains valid. */ }
		const tier = subscriptionTiers.find(candidate => candidate.id === planId);
		if (tier && hasActivated(next, previous)) {
			setCelebration({ plan: tier.name, id: crypto.randomUUID() });
			window.dispatchEvent(new Event('tora-subscription-changed'));
		} else {
			setCelebration(current => source === 'app-store' && current?.plan === tier?.name ? current : null);
		}
	}, [accountKey, planId, source]);

	const viewQuota = () => {
		setCelebration(null);
		openSettings('quota');
	};

	return (
		<AnimatePresence>
			{celebration && (
				<motion.aside
					className="tora-subscription-celebration"
					key={celebration.id}
					data-testid="desktop-subscription-celebration"
					data-motion={effective}
					initial={reduced ? false : { opacity: 0, y: 12, scale: 0.984 }}
					animate={{ opacity: 1, y: 0, scale: 1 }}
					exit={reduced ? undefined : { opacity: 0, y: 5, transition: { duration: 0.16 } }}
					transition={{ duration: reduced ? 0 : 0.36, ease: [0.22, 1, 0.36, 1] }}
					onKeyDown={event => {
						if (event.key === 'Escape') { event.stopPropagation(); setCelebration(null); }
					}}
				>
					<SubscriptionCelebrationArtwork motion={effective} />
					<div className="tora-subscription-celebration__content">
						<div role="status" aria-live="polite" aria-atomic="true">
							<p className="tora-subscription-celebration__status">{t('subscription.activated')}</p>
							<p className="tora-subscription-celebration__plan">{celebration.plan}</p>
						</div>
						<button type="button" onClick={viewQuota} className="tora-subscription-celebration__action">
							{t('quotaSettings.viewQuota')} <ArrowUpRight size={15} aria-hidden="true" />
						</button>
					</div>
					<button type="button" onClick={() => setCelebration(null)} className="tora-subscription-celebration__close" aria-label={t('common.close')}>
						<X size={18} aria-hidden="true" />
					</button>
				</motion.aside>
			)}
		</AnimatePresence>
	);
}

export function SubscriptionCelebrationNotice() {
	const { subscription } = useAccountPresence();
	return subscription
		? <AccountSubscriptionCelebration key={subscription.accountKey} {...subscription} />
		: null;
}
