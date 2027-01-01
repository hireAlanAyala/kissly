-- The kit's app: the same tables for every language's copy of it.
CREATE TABLE items (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  price_cents INTEGER NOT NULL,
  weight REAL,
  sold_out INTEGER NOT NULL
);

CREATE TABLE notes (
  id TEXT PRIMARY KEY,
  visitor TEXT NOT NULL,
  name TEXT NOT NULL,
  pinned INTEGER NOT NULL,
  parent TEXT,
  added_at INTEGER NOT NULL
);

CREATE TABLE users (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL
);

CREATE TABLE codes (
  code TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  sent_at INTEGER NOT NULL
);

CREATE TABLE sign_ins (
  user_id TEXT NOT NULL,
  at_us INTEGER NOT NULL
);
