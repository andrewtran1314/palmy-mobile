-- Share links expire (default 30 days from creation) — a public link should
-- not live forever unless the owner keeps re-sharing.
ALTER TABLE shares ADD COLUMN expires_at INTEGER;
