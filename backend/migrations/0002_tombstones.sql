-- Content-free tombstones: a deleted record keeps only its sync metadata
-- (data becomes NULL), and a per-user purge watermark lets stale clients
-- detect that rows were dropped under their cursor.
CREATE TABLE records_new (
    user_id TEXT NOT NULL,
    tbl TEXT NOT NULL,
    id TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted_at INTEGER,
    device_id TEXT,
    data TEXT,
    server_seq INTEGER NOT NULL,
    PRIMARY KEY (user_id, tbl, id)
);
INSERT INTO records_new
    SELECT user_id, tbl, id, updated_at, deleted_at, device_id, data, server_seq
    FROM records;
DROP TABLE records;
ALTER TABLE records_new RENAME TO records;
CREATE INDEX IF NOT EXISTS idx_records_seq ON records(user_id, server_seq);

CREATE TABLE IF NOT EXISTS user_sync_state (
    user_id TEXT PRIMARY KEY,
    purged_before_seq INTEGER NOT NULL DEFAULT 0
);
