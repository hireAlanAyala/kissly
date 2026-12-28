CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  starts_at INTEGER NOT NULL,
  paid_cents INTEGER NOT NULL,
  back_cents INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('paid', 'cancelled')),
  refund TEXT NOT NULL CHECK (refund IN ('none', 'asking', 'done', 'unknown'))
) STRICT;
