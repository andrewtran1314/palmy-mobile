CREATE TABLE email_codes (
    email TEXT PRIMARY KEY,
    challenge_id TEXT NOT NULL,
    digest TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0)
);
CREATE INDEX idx_email_codes_expiry ON email_codes(expires_at);
CREATE INDEX idx_identities_normalized_email ON identities(lower(email));
