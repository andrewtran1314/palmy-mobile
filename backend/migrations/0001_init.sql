-- Palmy cloud: users, identities, sessions, generic sync records, file index.
CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    email TEXT,
    name TEXT,
    created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS identities (
    provider TEXT NOT NULL,
    subject TEXT NOT NULL,
    user_id TEXT NOT NULL,
    email TEXT,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (provider, subject)
);
CREATE INDEX IF NOT EXISTS idx_identities_user ON identities(user_id);

CREATE TABLE IF NOT EXISTS sessions (
    token_hash TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    device_id TEXT,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id);

-- One generic table keeps sync schema-agnostic.
CREATE TABLE IF NOT EXISTS records (
    user_id TEXT NOT NULL,
    tbl TEXT NOT NULL,
    id TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted_at INTEGER,
    device_id TEXT,
    data TEXT NOT NULL,
    server_seq INTEGER NOT NULL,
    PRIMARY KEY (user_id, tbl, id)
);
CREATE INDEX IF NOT EXISTS idx_records_seq ON records(user_id, server_seq);

CREATE TABLE IF NOT EXISTS files (
    user_id TEXT NOT NULL,
    key TEXT NOT NULL,
    size INTEGER NOT NULL,
    mime TEXT,
    sha256 TEXT,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, key)
);
