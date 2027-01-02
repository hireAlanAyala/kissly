-- A generated file is kept as its lines, an action's under their own hash: a
-- build whose action has the same lines as another's keeps no more than that.

DROP TABLE outputs;

CREATE TABLE lines (                 -- written together and whole, never changed
  lines_hash TEXT NOT NULL,          -- of all rows under it
  section INTEGER NOT NULL,          -- which part of which file (`compile_lines.Section`)
  place TEXT NOT NULL,               -- in the section; what is of the whole build is first
  piece INTEGER NOT NULL,            -- of a text too long for one row
  text TEXT NOT NULL,
  PRIMARY KEY (lines_hash, section, place, piece)
) WITHOUT ROWID;

CREATE TABLE made (                  -- what an action's lines follow from, and the lines
  made_of TEXT PRIMARY KEY,          -- a second row with other lines: an input is not in it
  action INTEGER NOT NULL,
  lines_hash TEXT NOT NULL
) WITHOUT ROWID;

CREATE TABLE build_lines (           -- of which lines a build's files are
  build INTEGER NOT NULL,
  number INTEGER NOT NULL,           -- the action's; -1: of the whole build
  lines_hash TEXT NOT NULL,
  PRIMARY KEY (build, number)
) WITHOUT ROWID;
