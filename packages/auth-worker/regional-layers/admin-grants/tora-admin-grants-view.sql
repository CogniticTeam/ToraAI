DROP VIEW IF EXISTS account_subscription_entitlements;

CREATE VIEW account_subscription_entitlements AS
SELECT user_id, plan_id, expires_at, five_hour_limit, week_limit, month_limit,
  CASE plan_id WHEN 'plus' THEN 1 WHEN 'pro' THEN 2 WHEN 'max5' THEN 3
    WHEN 'max20' THEN 4 WHEN 'ultra' THEN 5 WHEN 'ultrax' THEN 6 ELSE 0 END AS plan_rank,
  'legacy' AS source, 1 AS source_priority, 0 AS starts_at, NULL AS promotion_id
FROM user_subscription
UNION ALL
SELECT link.user_id, current.plan_id,
  CASE
    WHEN current.is_upgraded = 1 OR current.notification_status = 5
      OR (current.revoked_at > 0 AND current.refund_reversed_at <= current.revoked_at) THEN 0
    WHEN current.notification_status = 4 THEN MAX(current.expires_at, current.grace_expires_at)
    ELSE current.expires_at
  END AS expires_at,
  current.five_hour_limit, current.week_limit, 0 AS month_limit, current.plan_rank,
  'app-store' AS source, 0 AS source_priority, 0 AS starts_at, NULL AS promotion_id
FROM app_store_subscription_links AS link
JOIN app_store_subscription_transactions AS current
  ON current.environment = link.environment AND current.original_transaction_id = link.original_transaction_id
WHERE NOT EXISTS (
  SELECT 1 FROM app_store_subscription_transactions AS newer
  WHERE newer.environment = current.environment AND newer.original_transaction_id = current.original_transaction_id
    AND (newer.purchased_at > current.purchased_at OR (
      newer.purchased_at = current.purchased_at
      AND (length(newer.transaction_id), newer.transaction_id) > (length(current.transaction_id), current.transaction_id)
    ))
)
UNION ALL
SELECT users.id, promo.plan_id, promo.ends_at, promo.five_hour_limit, promo.week_limit, promo.month_limit,
  promo.plan_rank, 'promotion' AS source, -1 AS source_priority, promo.starts_at, promo.id
FROM users CROSS JOIN subscription_promotions AS promo
UNION ALL
SELECT user_id, plan_id, expires_at, five_hour_limit, week_limit, month_limit,
  plan_rank, 'admin' AS source, 0 AS source_priority, starts_at, NULL AS promotion_id
FROM admin_subscription_grants;
