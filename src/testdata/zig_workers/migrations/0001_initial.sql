CREATE TABLE jobs (
  id TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  state TEXT NOT NULL
    CONSTRAINT job_state CHECK (state IN ('counting', 'counted', 'failed')),
  words INTEGER NOT NULL DEFAULT 0,
  reason TEXT NOT NULL DEFAULT '',
  swept INTEGER NOT NULL DEFAULT 0
);
