-- Public meeting shares: unguessable link → frozen summary snapshot.
-- Revoke = DELETE. Transcript inclusion is opt-in at share time.
CREATE TABLE IF NOT EXISTS shares (
    id TEXT PRIMARY KEY,          -- 22-char base64url, 128-bit random
    user_id TEXT NOT NULL,
    item_id TEXT NOT NULL,
    snapshot TEXT NOT NULL,       -- JSON: title/date/duration/summary/notes[/transcript]
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_shares_user ON shares(user_id);
CREATE INDEX IF NOT EXISTS idx_shares_item ON shares(item_id);
