CREATE TABLE jobs (
  id TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  state TEXT NOT NULL
    CONSTRAINT job_state CHECK (state IN ('counting', 'counted', 'failed')),
  words INTEGER NOT NULL DEFAULT 0,
  reason TEXT NOT NULL DEFAULT '',
  swept INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE files (
  id TEXT PRIMARY KEY,
  visitor TEXT NOT NULL,
  file TEXT NOT NULL,
  small TEXT NOT NULL DEFAULT '',
  failed TEXT NOT NULL DEFAULT ''
);
