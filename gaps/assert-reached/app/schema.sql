CREATE TABLE rooms (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL CONSTRAINT room_name_length CHECK (length(name) BETWEEN 1 AND 60),
  hour_cents INTEGER NOT NULL CONSTRAINT room_price CHECK (hour_cents BETWEEN 1 AND 100000),
  capacity INTEGER NOT NULL CONSTRAINT room_capacity CHECK (capacity BETWEEN 1 AND 100)
) STRICT;

CREATE TABLE bookings (
  id TEXT PRIMARY KEY,
  visitor TEXT NOT NULL,
  room_id TEXT NOT NULL REFERENCES rooms (id),
  day INTEGER NOT NULL,
  hour INTEGER NOT NULL,
  people INTEGER NOT NULL,
  total_cents INTEGER NOT NULL,
  CONSTRAINT one_booking_an_hour UNIQUE (room_id, day, hour)
) STRICT;
