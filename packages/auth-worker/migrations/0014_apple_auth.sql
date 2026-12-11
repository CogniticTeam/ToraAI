CREATE TABLE IF NOT EXISTS apple_identities (subject TEXT PRIMARY KEY, user_id INTEGER NOT NULL UNIQUE REFERENCES users(id) ON DELETE CASCADE, email TEXT, created_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS apple_auth_challenges (id TEXT PRIMARY KEY, nonce_hash TEXT NOT NULL, intent TEXT NOT NULL CHECK(intent IN ('login','link')), user_id INTEGER, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS apple_auth_challenge_expiry ON apple_auth_challenges(expires_at);
