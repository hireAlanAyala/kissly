CREATE TABLE waits (
  id TEXT PRIMARY KEY,
  state TEXT NOT NULL CHECK (state IN ('waiting', 'offered', 'accepted', 'over')),
  asked_at INTEGER NOT NULL,
  ends_at INTEGER NOT NULL
) STRICT;
