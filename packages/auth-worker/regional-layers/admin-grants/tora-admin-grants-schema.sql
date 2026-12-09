CREATE TABLE IF NOT EXISTS admin_subscription_grants (
  user_id INTEGER PRIMARY KEY,
  plan_id TEXT NOT NULL,
  plan_rank INTEGER NOT NULL,
  starts_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  five_hour_limit INTEGER NOT NULL DEFAULT 0,
  week_limit INTEGER NOT NULL DEFAULT 0,
  month_limit INTEGER NOT NULL DEFAULT 0,
  operation_id TEXT NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS admin_subscription_grants_operation ON admin_subscription_grants(operation_id);

CREATE TABLE IF NOT EXISTS admin_grant_operations (
  id TEXT PRIMARY KEY,
  action TEXT NOT NULL,
  request TEXT NOT NULL,
  matched INTEGER NOT NULL DEFAULT 0,
  affected INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS admin_grant_operations_time ON admin_grant_operations(created_at);

CREATE TABLE IF NOT EXISTS admin_grant_targets (
  operation_id TEXT NOT NULL,
  user_id INTEGER NOT NULL,
  PRIMARY KEY (operation_id, user_id)
);

CREATE TABLE IF NOT EXISTS admin_grant_guard (ok INTEGER NOT NULL CHECK (ok = 1));

CREATE TABLE IF NOT EXISTS account_logins (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  estimated INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS account_logins_time ON account_logins(created_at, user_id);

CREATE INDEX IF NOT EXISTS account_logins_user ON account_logins(user_id, created_at);

INSERT INTO account_logins(user_id, created_at, estimated)
SELECT user_id, expires_at - 2592000000, 1 FROM sessions
WHERE NOT EXISTS (SELECT 1 FROM account_logins);

CREATE TRIGGER IF NOT EXISTS account_login_record AFTER INSERT ON sessions BEGIN
  INSERT INTO account_logins(user_id, created_at) VALUES (NEW.user_id, CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER));
END;
