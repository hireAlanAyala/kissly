# Changing a live site: what happens to its rows, its open pages and its start?

| You changed | Its rows | Open pages | Do first |
|---|---|---|---|
| Tables | The start applies the migration, before it answers anybody | Go on working | A backup, and a try on a copy |
| A page's script, or only the lines it stands on, or an action's address | Untouched | Say "This page is out of date. Nothing was changed. Reload to continue." at the next press | |
| Anything else | Untouched | Go on working | |

At every update people wait a second or two, longer for a long migration. Who
was signed in stays signed in. A request in that moment gets its answer first;
one that takes over 5 seconds is cut off, and may or may not be saved. Live
pages come back by themselves with the new version. **A worker that was running
is cut off**: its failure action runs, with `"no_answer"`. If your workers take
payments, update in a quiet hour.

The commands of an update, and how to go back:
[on the internet](on-the-internet.md#7-update-it).

## Change a table

`schema.sql` makes a new database. `migrations/` changes one that exists. Write
the change in both: the build refuses the project while they differ, and shows
the lines to write.

**A new column** goes last in its table, and in the next file:

```sql
-- migrations/0002_add_items_weight.sql
ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;
```

- The name is four digits, `_`, a name and `.sql`, with no number missing.
- **It runs once on each database. Never edit one that was applied**: write the
  next.
- It is saved whole or not at all. Of two, the first stays when the second
  fails, so ship one you are unsure of alone.
- A row it inserts is in `schema.sql` too, its values written out.
- No default is the current time or random. Give the value in the `INSERT`.

**On your own machine** `kissly dev` applies it at the save. To change one
that `dev` has applied and nobody else has, `kissly reset` deletes the
development database, and `dev` makes a new one.

### A new constraint, or a column removed or changed

SQLite cannot change those in place. Make the table again, in this order:

```sql
-- migrations/0003_items_named.sql
DROP VIEW item_names;

CREATE TABLE items_new (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL CHECK (name != ''),
  weight INTEGER NOT NULL DEFAULT 0
);
INSERT INTO items_new (id, name, weight) SELECT id, name, weight FROM items;
DROP TABLE items;
ALTER TABLE items_new RENAME TO items;

CREATE INDEX items_by_name ON items (name);
CREATE VIEW item_names AS SELECT name FROM items;
```

- **Rename the new table last.** The other way round, every `REFERENCES items`
  follows the old one.
- Drop a view that reads the table first, and make it again after. The table's
  indexes and triggers go with it: make them again too.
- Rows of other tables that name this one are kept.
- It needs about twice the table's size on the disk until it ends.
- **A row that the new rule refuses stops it, and nothing is changed.** Correct
  such rows in the migration, before the copy. With no true value to give them,
  leave the constraint out and keep the rule in the handler.

## Rows from before

A rule that changes for new rows only needs a test on old ones, which no test
makes any more. Keep them **before** you change the code:
[kept rows](testing-kept-rows.md).

Then try the whole version on real data. Restore a backup into a folder of its
own, and start on that:

```
kissly restore --as=trial --data=/var/lib/shop-try /mnt/backups/shop-2026-12-27.db
```

`--as=trial` says that it is a copy to look at. It runs no cron and no worker, so
it charges no card and sends no mail, and it never erases a file that the backup
names. It holds people's real data. To try one worker, give the trial a test key
for its service and name it at the start: `--run=send_code`
([what a trial does not run](build-dev-deploy.md#what-a-trial-does-not-run)).

## Go back

- **It did not start**: nothing was changed. Start the old version from its own
  folder.
- **It ran, and had no migration**: the same.
- **It ran, and had one**: the old version refuses the database. Restore the
  backup made just before the update. What was saved since is lost, so look at
  the new version soon after its start.

A migration is not undone. The way back is that backup, or a new migration.

## When the server refuses a database

It says which of these it found. It changed nothing, or undid the migration
whole.

| The database | What to do |
|---|---|
| is newer than this server | Start the build that has the migration, or restore the backup made before it |
| had a migration that has changed since | Put the file back, and write the change as a new one |
| had another migration under the number (two branches) | Keep the applied one, and give the other the next number |
| has tables and no record of migrations | No server made it: check `--data` |
| has tables something else changed | Undo it, and write it as a migration |
| has rows a migration cannot take, or no disk for it | Correct them, or make room |
| has rows whose foreign key names no row | Correct them. The `sqlite3` tool checks no foreign key until you say `PRAGMA foreign_keys = ON;` |
| is in use, or locked | Stop the other server, or the program it names |
| does not take a setting: it is on a network drive | `backup` it, and `restore` it into a folder on a disk of the machine |
| cannot be read, or is damaged | [Restore](build-dev-deploy.md#backups) your last backup |

## A newer Kissly

Put the new `kissly` in the place of the old one, and write its version in
`.framework`. Then run `kissly build` and `kissly check`: the build says
what your code may no longer do. A server of the new version may want a flag
your start command does not give. It says which, and does not start: try it
before you replace the site's.
[The files to compare](build-dev-deploy.md#move-to-a-newer-kissly).
