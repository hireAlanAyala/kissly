CREATE TABLE orders (
  id TEXT PRIMARY KEY,
  charge_id TEXT NOT NULL UNIQUE,
  payment TEXT NOT NULL CHECK (payment IN ('charging', 'paid', 'declined')),
  asked_at INTEGER NOT NULL
) STRICT;
