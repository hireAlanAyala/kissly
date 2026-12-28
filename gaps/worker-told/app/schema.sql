CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  hours INTEGER NOT NULL,
  total_cents INTEGER NOT NULL,
  payment TEXT NOT NULL CHECK (payment IN ('charging', 'paid', 'unknown'))
) STRICT;
