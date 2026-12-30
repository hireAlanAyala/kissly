-- A closing list is made whole, and its tasks are then done one by one.
CREATE TABLE tasks (
  id TEXT PRIMARY KEY,
  list_id TEXT NOT NULL,
  place INTEGER NOT NULL,
  name TEXT NOT NULL
    CONSTRAINT task_name_length CHECK (length(name) BETWEEN 1 AND 60),
  done_at INTEGER,
  UNIQUE (list_id, place)
);
