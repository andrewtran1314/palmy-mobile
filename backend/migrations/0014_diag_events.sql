-- Client diagnostic uploads (e.g. unfinished notification-tap breadcrumbs
-- from a crashed run). Soft-authed: user_id is nullable so a crash before
-- sign-in can still report.
CREATE TABLE IF NOT EXISTS diag_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id TEXT,
  kind TEXT NOT NULL,
  trace TEXT NOT NULL,
  app_version TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_diag_events_created ON diag_events(created_at);
