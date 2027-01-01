CREATE TABLE hello_guests (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL
    CONSTRAINT hello_name_length CHECK (length(name) BETWEEN 1 AND 40),
  card TEXT NOT NULL DEFAULT '',
  failed TEXT NOT NULL DEFAULT '',
  seen INTEGER NOT NULL DEFAULT 0
);
