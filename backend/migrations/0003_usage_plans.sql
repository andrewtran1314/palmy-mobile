-- Weekly usage counters keyed by subject (user or device) + StoreKit plans.
CREATE TABLE IF NOT EXISTS usage (
    subject TEXT NOT NULL,
    week TEXT NOT NULL,
    ai INTEGER NOT NULL DEFAULT 0,
    voice_words INTEGER NOT NULL DEFAULT 0,
    voice_seconds INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (subject, week)
);

CREATE TABLE IF NOT EXISTS plans (
    user_id TEXT PRIMARY KEY,
    tier TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    original_transaction_id TEXT,
    environment TEXT,
    updated_at INTEGER NOT NULL
);
