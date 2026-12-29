CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  starts_at INTEGER NOT NULL,
  paid_cents INTEGER NOT NULL CHECK (paid_cents > 0),
  refund_cents INTEGER
) STRICT;
