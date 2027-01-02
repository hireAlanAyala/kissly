-- The lines of a build's actions are made in parts, each one action's work.

CREATE TABLE parts_made (            -- a part of the lines that are not of the whole build
  build INTEGER NOT NULL,
  part INTEGER NOT NULL,             -- each after the one before it
  made_to INTEGER NOT NULL,          -- the actions that have their lines, up to and with this part's
  checksum INTEGER NOT NULL,         -- of the registry of these (`emit.registry_checksum`)
  statuses_to INTEGER NOT NULL,      -- the project's own statuses that have theirs, by name
  PRIMARY KEY (build, part)
) WITHOUT ROWID;

-- A part asks for the facts of its own actions, and for who names them: it
-- reads no other's, or each part would read the whole project.
CREATE INDEX facts_of_action ON facts (version, action);
CREATE INDEX facts_of_kind ON facts (version, kind, name);
