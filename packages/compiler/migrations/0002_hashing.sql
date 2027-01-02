-- A source longer than one action reads is hashed in steps.

CREATE TABLE hashing (               -- a step in hashing a text too long for one action
  build INTEGER NOT NULL, text_hash TEXT NOT NULL,
  pieces_done INTEGER NOT NULL,      -- from the first on; the row with the most is how far it is
  state BLOB NOT NULL,               -- what SHA-256 had come to: its eight words
  PRIMARY KEY (build, text_hash, pieces_done)
) WITHOUT ROWID;
