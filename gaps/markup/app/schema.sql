CREATE TABLE rooms (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL CONSTRAINT room_name_length CHECK (length(name) BETWEEN 1 AND 60)
) STRICT;
