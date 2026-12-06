-- Email/password accounts: PBKDF2 credentials keyed by user_id; sign-in is
-- through identities provider='password' with subject=normalized email.
-- email_verified defaults 1 (existing Google/Apple users are verified);
-- password signups insert users with email_verified=0 until verification ships.
ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 1;

CREATE TABLE IF NOT EXISTS credentials (
    user_id TEXT PRIMARY KEY,
    password_hash TEXT NOT NULL,  -- base64 PBKDF2-SHA256
    salt TEXT NOT NULL,           -- base64, 16 bytes
    iterations INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);
