-- Free-plan file retention: expires_at is NULL for Pro files, set to
-- created_at + 7d for Free. `expired` marks objects already deleted by the
-- cron; the row stays so clients can be told why the file is gone.
-- grace_until (plans) is the file-retention deadline after Pro lapses.
ALTER TABLE files ADD COLUMN expires_at INTEGER;
ALTER TABLE files ADD COLUMN expired INTEGER NOT NULL DEFAULT 0;
ALTER TABLE plans ADD COLUMN grace_until INTEGER;
-- ai_half counts off-topic Ask-Palmy queries: two halves = one AI use.
ALTER TABLE usage ADD COLUMN ai_half INTEGER NOT NULL DEFAULT 0;

-- Existing files get the policy applied as if uploaded today under the
-- current plan (pro rows keep NULL).
UPDATE files SET expires_at = created_at + 604800000
WHERE user_id NOT IN (
    SELECT user_id FROM plans
    WHERE tier = 'pro' AND expires_at > CAST(strftime('%s', 'now') AS INTEGER) * 1000
);
