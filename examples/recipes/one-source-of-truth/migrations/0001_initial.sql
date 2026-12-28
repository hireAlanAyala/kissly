CREATE TABLE tasks (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  col TEXT NOT NULL CHECK (col IN ('todo', 'doing', 'done')),
  place INTEGER NOT NULL
) STRICT;
