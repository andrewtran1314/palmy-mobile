-- RevenueCat webhook idempotency: one row per processed event id.
CREATE TABLE IF NOT EXISTS rc_events (
    id TEXT PRIMARY KEY,
    at INTEGER NOT NULL
);
