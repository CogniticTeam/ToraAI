CREATE TABLE IF NOT EXISTS official_plugin_connections (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  plugin TEXT NOT NULL,
  grant_id TEXT NOT NULL,
  credentials TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  refresh_lock TEXT,
  lock_until INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (user_id, plugin)
);

CREATE TABLE IF NOT EXISTS official_plugin_flows (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  plugin TEXT NOT NULL,
  state_hash TEXT NOT NULL,
  handoff_hash TEXT NOT NULL,
  verifier TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  claimed INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (user_id, plugin)
);

CREATE TABLE IF NOT EXISTS official_plugin_chats (
  user_id INTEGER NOT NULL,
  plugin TEXT NOT NULL,
  chat_id TEXT NOT NULL,
  grant_id TEXT NOT NULL,
  PRIMARY KEY (user_id, plugin, chat_id),
  FOREIGN KEY (user_id, plugin) REFERENCES official_plugin_connections(user_id, plugin) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS official_plugin_calls (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  call_id TEXT NOT NULL,
  chat_id TEXT NOT NULL,
  plugin TEXT NOT NULL,
  tool TEXT NOT NULL,
  fingerprint TEXT NOT NULL,
  status TEXT NOT NULL,
  draft_id TEXT,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, call_id)
);

CREATE INDEX IF NOT EXISTS idx_official_plugin_calls_time ON official_plugin_calls(created_at);
