CREATE TABLE payments (
  id TEXT PRIMARY KEY,
  state TEXT NOT NULL CHECK (state IN ('asking', 'paid', 'unknown')),
  asked_at INTEGER NOT NULL
) STRICT;
