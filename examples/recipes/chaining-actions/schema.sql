CREATE TABLE notes (
  id TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('summarizing', 'ready', 'failed')),
  summary TEXT
) STRICT;
