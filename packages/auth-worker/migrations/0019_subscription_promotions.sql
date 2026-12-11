CREATE TABLE IF NOT EXISTS subscription_promotions (
  id TEXT PRIMARY KEY,
  plan_id TEXT NOT NULL,
  plan_rank INTEGER NOT NULL,
  starts_at INTEGER NOT NULL,
  ends_at INTEGER NOT NULL CHECK (ends_at > starts_at),
  five_hour_limit INTEGER NOT NULL DEFAULT 0,
  week_limit INTEGER NOT NULL DEFAULT 0,
  month_limit INTEGER NOT NULL DEFAULT 0
);

INSERT INTO subscription_promotions(id, plan_id, plan_rank, starts_at, ends_at, five_hour_limit, week_limit, month_limit)
VALUES ('holiday-2026-pro', 'pro', 2, 1798174800000, 1798779600000, 1000000000, 3200000000, 0)
ON CONFLICT(id) DO NOTHING;

CREATE TABLE IF NOT EXISTS promotion_usage (
  user_id INTEGER NOT NULL,
  request_id TEXT NOT NULL,
  promotion_id TEXT NOT NULL,
  PRIMARY KEY (user_id, request_id)
);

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
FROM users CROSS JOIN subscription_promotions AS promo;

DROP TRIGGER IF EXISTS account_quota_reset_guard;

CREATE TRIGGER account_quota_reset_guard BEFORE INSERT ON quota_reset_events BEGIN
  SELECT CASE WHEN EXISTS (
    SELECT 1 FROM usage_log WHERE user_id = NEW.user_id
      AND status = 'pending' AND created_at > NEW.created_at - 300000
  ) THEN RAISE(ABORT, 'QUOTA_RESET_BUSY') END;
  SELECT CASE WHEN NEW.card_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM quota_reset_cards WHERE id = NEW.card_id AND user_id = NEW.user_id
      AND used_at IS NULL AND expires_at > NEW.created_at
  ) THEN RAISE(ABORT, 'RESET_CARD_UNAVAILABLE') END;
  SELECT CASE WHEN NEW.card_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM account_subscription_entitlements WHERE user_id = NEW.user_id
      AND starts_at <= NEW.created_at AND expires_at > NEW.created_at
      AND (five_hour_limit > 0 OR week_limit > 0 OR month_limit > 0)
  ) THEN RAISE(ABORT, 'RESET_SUBSCRIPTION_REQUIRED') END;
END;

DROP TRIGGER IF EXISTS account_agent_credit_quota;

CREATE TRIGGER account_agent_credit_quota BEFORE INSERT ON usage_log BEGIN
  SELECT CASE WHEN NOT EXISTS (
    SELECT 1 FROM account_subscription_entitlements WHERE user_id = NEW.user_id
      AND starts_at <= NEW.created_at AND expires_at > NEW.created_at
      AND (five_hour_limit > 0 OR week_limit > 0 OR month_limit > 0)
  ) THEN RAISE(ABORT, 'AGENT_SUBSCRIPTION_REQUIRED') END;
  SELECT CASE WHEN EXISTS (
    SELECT 1 FROM (
      SELECT * FROM account_subscription_entitlements WHERE user_id = NEW.user_id
        AND starts_at <= NEW.created_at AND expires_at > NEW.created_at
      ORDER BY plan_rank DESC, source_priority DESC, expires_at DESC LIMIT 1
    ) AS entitlement
    WHERE (entitlement.five_hour_limit = 0 AND entitlement.week_limit = 0 AND entitlement.month_limit = 0)
      OR EXISTS (
        SELECT 1
        FROM (
          SELECT 18000000 AS span, entitlement.five_hour_limit AS quota_limit
          UNION ALL SELECT 604800000, entitlement.week_limit
          UNION ALL SELECT 2592000000, entitlement.month_limit
        ) AS window
        WHERE window.quota_limit > 0 AND NEW.credit_micro + NEW.held_micro + (
          SELECT COALESCE(SUM(credit_micro + held_micro), 0) FROM usage_log
          WHERE user_id = NEW.user_id AND rowid > COALESCE(
            (SELECT reset_seq FROM quota_reset_state WHERE user_id = NEW.user_id), 0
          ) AND created_at > NEW.created_at - window.span
            AND (entitlement.source = 'promotion' OR NOT EXISTS (
              SELECT 1 FROM promotion_usage AS promoted
              WHERE promoted.user_id = usage_log.user_id AND promoted.request_id = usage_log.request_id
            ))
        ) > window.quota_limit
      )
  ) THEN RAISE(ABORT, 'AGENT_CREDIT_LIMIT') END;
END;

DROP TRIGGER IF EXISTS account_promotion_usage;

CREATE TRIGGER account_promotion_usage AFTER INSERT ON usage_log BEGIN
  INSERT OR IGNORE INTO promotion_usage(user_id, request_id, promotion_id)
  SELECT NEW.user_id, NEW.request_id, entitlement.promotion_id
  FROM (
    SELECT * FROM account_subscription_entitlements WHERE user_id = NEW.user_id
      AND starts_at <= NEW.created_at AND expires_at > NEW.created_at
    ORDER BY plan_rank DESC, source_priority DESC, expires_at DESC LIMIT 1
  ) AS entitlement
  WHERE entitlement.promotion_id IS NOT NULL;
END;
