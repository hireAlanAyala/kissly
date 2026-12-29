-- A booking made before today keeps the terms it was sold on: all of
-- its price back. One made from today gets half.
ALTER TABLE bookings ADD COLUMN terms INTEGER NOT NULL DEFAULT 1 CHECK (terms IN (1, 2));
UPDATE bookings SET terms = 2;
