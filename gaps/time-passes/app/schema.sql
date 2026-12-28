CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  starts_at INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('booked', 'cancelled'))
) STRICT;
