CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  hold_until INTEGER NOT NULL
) STRICT;

-- One mail for a booking, by the booking's id.
CREATE TABLE mails (
  id TEXT PRIMARY KEY REFERENCES bookings (id),
  state TEXT NOT NULL CHECK (state IN ('due', 'sending', 'sent'))
) STRICT;
