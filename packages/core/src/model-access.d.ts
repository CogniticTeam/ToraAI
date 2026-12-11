export const PLAN_RANKS: Readonly<Record<string, number>>;
export const MODEL_MINIMUM_PLAN: Readonly<Record<string, string>>;
export function hasModelSubscription(
  model: string,
  subscription?: { planId?: string } | null,
  minimumPlan?: string | null,
): boolean;
