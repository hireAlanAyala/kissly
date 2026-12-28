CREATE TABLE rooms (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL CONSTRAINT room_name_length CHECK (length(name) BETWEEN 1 AND 60),
  hour_cents INTEGER NOT NULL CONSTRAINT room_price CHECK (hour_cents BETWEEN 1 AND 100000)
) STRICT;
