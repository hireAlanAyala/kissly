CREATE TABLE payments (
  id TEXT PRIMARY KEY,
  card TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('asking', 'paid', 'refused', 'unknown'))
) STRICT;
