CREATE TABLE usage_carry_debits (
    id TEXT PRIMARY KEY,
    week TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    ai INTEGER NOT NULL,
    ai_half INTEGER NOT NULL,
    voice_words INTEGER NOT NULL,
    voice_seconds INTEGER NOT NULL
);
CREATE INDEX idx_usage_carry_expiry ON usage_carry_debits(expires_at);

CREATE TABLE usage_carry_aliases (
    digest TEXT NOT NULL,
    debit_id TEXT NOT NULL REFERENCES usage_carry_debits(id) ON DELETE CASCADE,
    PRIMARY KEY (digest, debit_id)
);
CREATE INDEX idx_usage_carry_alias_debit ON usage_carry_aliases(debit_id);

CREATE TABLE usage_carry_claims (
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debit_id TEXT NOT NULL REFERENCES usage_carry_debits(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, debit_id)
);
CREATE INDEX idx_usage_carry_claim_debit ON usage_carry_claims(debit_id);
