-- Rows kept by `tiger-web check --keep` from tests/ann_books.test,
-- as migration 0001_initial.sql left the tables.
-- A test begins from them: `from kept/0001_january.sql` under its name,
-- then an `at`.
INSERT INTO bookings (rowid, id, starts_at, paid_cents, refund_cents) VALUES (1, '70d14f2d84f6b984314013d3a00d04eb', 1772791200000, 8000, NULL);
