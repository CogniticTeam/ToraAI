CREATE TABLE IF NOT EXISTS image_generation_days (
 user_id INTEGER NOT NULL REFERENCES users(id), day TEXT NOT NULL,
 used_units INTEGER NOT NULL DEFAULT 0 CHECK(used_units BETWEEN 0 AND 60),
 PRIMARY KEY(user_id,day)
);
CREATE TABLE IF NOT EXISTS image_generation_requests (
 user_id INTEGER NOT NULL REFERENCES users(id), request_id TEXT NOT NULL,
 day TEXT NOT NULL, model TEXT NOT NULL, fingerprint TEXT NOT NULL,
 units INTEGER NOT NULL CHECK(units IN (1,2,4,10)),
 status TEXT NOT NULL CHECK(status IN ('pending','complete','failed')),
 result_url TEXT, error_code TEXT, created_at INTEGER NOT NULL,
 PRIMARY KEY(user_id,request_id)
);
CREATE INDEX IF NOT EXISTS image_generation_pending ON image_generation_requests(status,created_at);
CREATE TRIGGER IF NOT EXISTS image_generation_budget BEFORE INSERT ON image_generation_requests
WHEN COALESCE((SELECT used_units FROM image_generation_days WHERE user_id=NEW.user_id AND day=NEW.day),60)+NEW.units>60
BEGIN SELECT RAISE(ABORT,'IMAGE_QUOTA_EXHAUSTED'); END;
CREATE TRIGGER IF NOT EXISTS image_generation_reserve AFTER INSERT ON image_generation_requests
BEGIN UPDATE image_generation_days SET used_units=used_units+NEW.units WHERE user_id=NEW.user_id AND day=NEW.day; END;
CREATE TRIGGER IF NOT EXISTS image_generation_refund AFTER UPDATE OF status ON image_generation_requests
WHEN OLD.status='pending' AND NEW.status='failed'
BEGIN UPDATE image_generation_days SET used_units=used_units-OLD.units WHERE user_id=OLD.user_id AND day=OLD.day; END;
