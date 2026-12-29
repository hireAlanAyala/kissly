-- Rows kept by `kissly check --keep` from tests/ann_books.test,
-- as migration 0001_initial.sql left the tables.
-- A test begins from them: `from kept/0001_january.sql` under its name,
-- then an `at`.
INSERT INTO bookings (rowid, id, starts_at, paid_cents, refund_cents) VALUES (1, 'a86b05663ddfcc60e740d14f010dac8f', 1772323200000, 8000, NULL);
