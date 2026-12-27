CREATE TABLE reports (
  id TEXT PRIMARY KEY,
  status TEXT NOT NULL CHECK (status IN ('working', 'ready', 'failed'))
) STRICT;
