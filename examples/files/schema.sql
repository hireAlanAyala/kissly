CREATE TABLE photos (
  id TEXT PRIMARY KEY,
  photo TEXT NOT NULL,
  small TEXT,
  status TEXT NOT NULL CHECK (status IN ('shrinking', 'ready', 'failed'))
) STRICT;

CREATE TABLE contracts (
  id TEXT PRIMARY KEY,
  visitor TEXT NOT NULL,
  file TEXT NOT NULL
) STRICT;
CREATE INDEX contracts_by_visitor ON contracts (visitor);
