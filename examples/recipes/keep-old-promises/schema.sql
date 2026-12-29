CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  starts_at INTEGER NOT NULL,
  paid_cents INTEGER NOT NULL,
  refund_cents INTEGER,
  terms INTEGER NOT NULL DEFAULT 1
) STRICT;
