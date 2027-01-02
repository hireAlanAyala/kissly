# The database's tables: numbered migrations

Owner, 2026-12-17 (`docs/plans/syntax-audit.md`, section 13), and the
design of 2026-12-25. It replaces the single `next_migration` function
and `kissly schema apply`.

A project says its tables twice, on purpose:

- `migrations/0001_initial.sql` onwards: how a database gets from
  nothing to what it is now. Each file runs once per database.
- `schema.sql`: what the tables are now. It makes a new database, and is
  the one place to read them.

The build proves that the two make the same database. The server is
compiled with both, runs on exactly that schema, and brings an older
database to it when it starts. The code: `src/dte/migrations.zig`
(the record, the refusals, one transaction per migration),
`src/annotation_migrations.zig` (the build's checks).

## What is held, and by whom

| | Who | When |
|---|---|---|
| All migrations on an empty database make what `schema.sql` makes: every table, index, trigger and view by the tokens of its SQL, every row by its value | the build, in two databases in memory | every build, and every save under `dev` |
| Numbers run from 0001, none missing, none twice; nothing else is in `migrations/` | the build | as above |
| A migration holds no BEGIN, COMMIT, SAVEPOINT, ATTACH, PRAGMA (but `quick_check`, which SQLite runs itself for some `ADD COLUMN`), temporary object or `framework_` name | SQLite's authorizer | the build, and again at the start |
| No column that SQLite adds only to an empty table | the build, from SQLite's own program for the statement (`EXPLAIN`) | the build |
| Every handler's SQL can be prepared on the tables `schema.sql` makes, and is given a value for each parameter where the call's text says how many it gives | the build: SQLite, never running it, with foreign keys on and the server's own refusals (`dte/authorizer.zig`) | the build (`src/annotation_queries.zig`) |
| A handler's SQL reads no clock and draws no randomness: what it names (`random()`, `CURRENT_TIMESTAMP`), in a view or a trigger it uses too | SQLite's authorizer (`denied` in `dte/authorizer.zig`) | the build, and the prepare |
| The same, for what only shows when it runs: `'now'` in any form, a column's default | the connection's clock and its own `random` and `randomblob` (`authorizer.zig`) | each step |
| No column's `DEFAULT` reads the clock or draws randomness | the build, running it as the server would (`default_refused`) | the build |
| The files compiled into the server are the ones the build checked | their SHA-256 (`digests_verify`) | every start |
| The database's migrations are the first of the server's, unchanged | the record, `framework_migrations` | every start |
| The tables are as the last migration left them | the copy of them, `framework_schema` | every start |
| Each foreign key names a row | `PRAGMA foreign_key_check` | in each migration's transaction, and at every start |
| Each write's foreign keys | `PRAGMA foreign_keys` on the server's one connection | every write |
| One server per database | a lock on the database's own file (`database_lock.zig`) | for as long as the server runs |

A migration that a real row refuses (a new `CHECK`, a new `UNIQUE`) can
only be found on the real database: it is rolled back whole and the
server does not start.

## The record

`framework_migrations` has a row per migration: number, name, the
SHA-256 of the file (what `sha256sum` prints), the time. The number and
the bytes are what a migration is. Its name is only shown.

`framework_schema` is the project's part of `sqlite_master`, copied in
the transaction of each migration. A digest would find the same
differences; the copy can also say which table was changed. It is a copy
of SQLite's own words and not a second statement of the schema: nothing
reads it but the comparison.

`PRAGMA user_version` is not used.

Each entry of the write-ahead log names the last migration too. Its SQL
is for the tables of that migration, so `wal-replay` stops before the
first entry of another one than the database's.

## A site's data

`kissly create --data=<folder>` makes the database and `start` only opens it,
as TigerBeetle's `format` and `start` do. A start that made what it did
not find turned a disk that was not mounted, a path typed wrong and a
deleted file into a new, empty site that answered every request
(`src/create_command.zig`, `src/data_folder.zig`).

- **A folder is named, not a file.** Which disk the data is on is the
  person's question. Which files a database is made of is not: a backup,
  a move or a deletion that knew only the one that was named lost rows.
- **`create` makes the database under another name**, closes and syncs
  it, and then renames it, never over a file (`renameat2`). A `create`
  that was killed left no database, and the next one starts again.
- **What `create` made is known by its lineage** (`framework_log`). A
  database without one is refused by `start`.
- **Refused by both**: a folder inside the project (a deployment
  replaces it), in memory, on a network or shared file system (SQLite's
  locks do not hold), in a container's own files (overlayfs: deleted
  with the container). A folder of another user is taken when this one
  may write in it, as a container platform gives a volume; the
  database's files have to be this user's. The file systems are a list of
  those known not to hold a database (`file_systems_refused`), so a new
  disk's file system is not refused for being unknown.
- **What is left of a deleted database is not covered up.** With a
  `-wal` or a log beside a database that is not there, or is empty,
  both refuse: SQLite would delete that `-wal`.
- **The database says whose it is** (`framework_data`, one row,
  `src/dte/data_mark.zig`): a development's, made by `dev` or `start
  --development`, or a site's, made by `create`. `reset` asks it, and
  deletes only the first (2026-12-28: a folder named wrong in `.framework`
  was enough to delete a site). No mark, or one that cannot be read, is
  a site's. It goes one way: `restore` writes "site" whatever the copy
  said, and so does a start without `--development`, since people's data
  goes in from then on. There is no `--force`: a person deletes the files.
  `dev` on a site's data is not refused, since a restored copy on a
  developer's machine is a site's too: it warns at its start
  (`site_data_warn` in `src/dev_machine.zig`).
- **A reset that was stopped is the third word of that row**
  ("resetting"), written before the first file goes; the database is the
  last that goes. An emptied file was the sign of it before, and a site's
  file that something cut looks the same.
  Each step is on the disk before the next may be, so a machine that
  loses its power there leaves the same (`src/reset_power_test.zig` cuts
  it after each, with any mix of what was not synced).
- **`dev` passes `--development`**: its database is there to be thrown
  away, so it is made when there is none, in any place. The same checks
  of the files and of the room are made.

## A server that lost its files

SQLite trusts names, and Linux keeps a deleted file for whoever has it
open: a server whose database was deleted answered every request as
saved, and 150 of 150 saves were gone with it. So once a tick, before
anything else, the server asks whether the three names (the database,
`-wal`, `-shm`) still lead to the files it has open
(`src/dte/database_files.zig`): three `stat` calls, one read of 32
bytes, and what SQLite has in memory. A request pays nothing.

- **Gone, or another file: the whole database is in the open files.**
  The server answers nothing more, kills its sidecars, closes its
  connections and its port, and writes the database out through its own
  connection into `site.db.rescued-<time>`; then it exits with 1
  (`src/rescue.zig`). A save made since the last tick is in those files,
  so a tick is soon enough. A stop signal looks first, for the same
  reason.
- **No room, no folder: it stays**, says why, and tries every two
  seconds, for as long as it takes: exiting would destroy the only copy.
  It holds no port meanwhile. Its unfinished file, `.rescuing`, is locked
  and stays there, empty, so that a start after a `kill -9` is refused
  and says what happened.
- **Smaller than what was saved needs: written over in place** (`cp`,
  `truncate`). Nothing true is left to copy. It exits, and leaves
  `.overwritten`, which a start refuses on. The size of a database can
  fall rightly, when another program commits a `VACUUM`: so it is held
  against the pages the `-shm` counts, with what is still in the `-wal`,
  and looked at twice. A `-wal` that was cut and written on again has its
  size and a hole: its header is read for that. The `-shm` cut loses
  nothing: SQLite makes it again.
- **`--development` copies nothing.** Its database is there to be thrown
  away, and `dev` makes a new one.
- **Until a restore has ended, every start refuses** (`unsettled_find` in
  `data_folder.zig`), `create` and `backup` too, and names the one
  command. What was saved must not be left behind unseen.

**What still loses saves.** A server killed before its copy is whole. A
file as large written over the database: seen only when `cp` cuts it first
and a tick falls between. Measured, looking every 10 ms: a smaller one
132 of 132 times; as large or larger 2 to 3 of 60 at 0.2 MB, 50 of 60 at
5 MB, 12 of 12 at 100 MB; written with no cut (`dd conv=notrunc`) never.
A database copied by hand beside an old `-wal`: a start cannot tell. In 5
of 5 trials it served, with old rows among the new, and 2 of the 5
databases were malformed after. The database being newer than its `-wal`
is no sign of it: a checkpoint leaves that too.

## A server that takes no saves

Built 2026-12-27. Before,
a disk that was full stopped the server at each save, and it was started
again to be stopped by the next.

A running server takes saves or does not. `saves.zig` decides which, as a
pure state machine; `server_saves.zig` tells it what the disk, the clock
and the lock are. While it does not, pages are answered, an action that
writes nothing is too, and a save is refused before it is tried (a Zig
handler's before its handle runs), with nothing changed. It ends by
itself.

| Why | Until |
|---|---|
| Under 64 MB free (`disk.free_min`), asked once a second | 128 MB are (`disk.free_resume`) |
| A save found no room though 64 MB are free: a quota, a limit of the database's own | One is tried after 1 s, then 2, 4, up to 60 |
| The last save is more than an hour ahead of the clock (`saves.clock_ahead_max_ms`) | It is not |
| Another program held the lock for a second | It lets go: asked once a tick |

**What it costs a save that goes in**: four tests of a boolean. The disk
is one `fstatfs` a second, the clock two reads that the tick makes anyway.

**The first refusal is said and recorded; the rest are counted**, one line
a minute, so that a busy site does not fill the log and the failure
record with one fact.

**Nothing a worker or a cron came to is lost.** The dispatch stays in the
pending index, which has room for each, and the action its run ended with
is submitted when saves are taken again; a cron stays due. Neither counts
as a failure or as a loss. No run is started whose end could not be
saved. In memory only: a server that is stopped before there is room ends
the run `no_answer` at the next start, as for any run it did not hear of
(`workers-places-and-lost-work.md` has the rest).

**A write of the server's own that is refused leaves the server running
and the write owed.** Another program's lock and a full disk are not
faults of the server: stopping for one loses the site for something that
ends by itself, and dropping the write loses the work. The server has
seven such writes that say a refusal the same way
(`Storage.own_write_failed`). Six are in the transaction of a save, and
a refusal there is the save's: rolled back, said with its reference,
tried again by whoever sent it, and saves end until the lock or the
disk is over.

| The write | In a save's transaction | A lock, a full disk |
|---|---|---|
| The save's COMMIT (`commit_or_full`) | It is its end | No lock is met there: the first write took it. Full: the save is refused whole |
| The log's place (`log_marker_advance`) | Yes | The save is refused whole. A row changed where it is needs no page, so a database that cannot grow does not refuse it |
| A user's sign-out everywhere, and the end of old ones (`revoke_write`) | Yes | The save is refused whole |
| A file's name (`pack_claim`) | Yes | The same |
| A file deleted (`storage_packs.delete`), a file given to a worker (`hold`) | Yes | The same |
| The end of a worker's holds (`storage_packs.holds_end`) | Yes, when the worker's action saves | The same |
| The same end, looked at again after a start or a refusal (`holds_sweep`) | **No** | Below |

The last has no save round it and nobody to tell. Until 2026-12-31 its
refusal was taken for a transaction that SQLite had ended, the word of
that stayed, and the next save stopped the server: a site that packs
files, a worker that named no action (allowed until 2027-01-01), and
another program holding the lock for over a second (`sqlite3` with a transaction open, a long
import). Now `own_write_failed` is told whether its caller had a
transaction open, and only such a one is marked as ended. The server
says one line, ends saves as after a save that met the same, and looks
at the holds again as a start does (`server_packs.zig`, `holds_sweep`):
no sooner than a second later (`holds_again_ticks`, with its reasoning)
and not while saves are refused, so a lock that is kept is asked for
once a tick and waited for once. Its two statements can each be made
again, and a file is erased only when no hold names it, so they need no
transaction. Nothing waits for them: the files are erased days later.

The other writes of the server's own outside a transaction (the hours of
uploads, a file's erasure, the packs' checkpoint) say a refusal as false
and are tried again by their own rounds. None marks a transaction.

Tested at each write, for the lock and for a database that cannot grow
(`src/dte/storage_own_writes_test.zig`), and through the server for the
last (`sim_sidecar_packs.zig`, "as a hold is let go"). With the old rule
put back, those fail at that one write and at no other.

**The wait for another program's lock stays one second.** The plan said
two ticks, since the whole site stands behind it. Measured (2026-12-27, an
SSD, the sqlite3 tool writing beside a server that saves without pause):
two ticks refuse 19 of 147 saves during honest writes of 1 to 200,000
rows, and one second refuses none, the longest taking 504 ms. What was
wrong was not the second but that every save waited it. Now only the first
does; the later ones are refused at once, and the tick asks for the lock
without waiting. With the lock held for ten seconds, pages took 1.0 s at
the worst and stood still for 1.0 s in all, where they had for 9.8 s.

What that costs: when honest writes hold the lock past the second, a save
that would have waited again, and might have got in, is refused. Measured
on a machine with twice the work it has cores for, where a second is
passed now and then: in 40 s of the same writes without a pause, saves
were refused in 5 to 7 stretches of 1.0 to 3.3 s, where waiting each time
gave 6 to 8 of 1.0 to 2.1 s. As many stretches, some a little longer.
More saves are refused in each, since each is told at once.

**The clock.** `start --clock-is-right=<day>` puts the last save's time at
the clock's, on that day (UTC) only (`main.clock_said_right`). What was
saved since is then the log's last entry, and the next start takes that
one's time and not the latest. A clock that jumps ahead of the machine's
counter (`CLOCK_BOOTTIME`) by more than an hour is said in the log and
taken: a machine that was paused does that. What this does not mend: rows
saved with the wrong time, and a user revoked while the clock was ahead,
who is signed out until the clock reaches the time of it.

## Backup and restore

`src/backup_command.zig`, `src/restore_command.zig`, and what the two and
the rescue share, `src/dte/database_copy.zig`.

- **SQLite's own backup, in one step.** It is one moment, and a reader in
  `-wal` mode stands in no writer's way: 864 MB took 0.43 s under saves
  without pause, none refused and none slower. Then `integrity_check` (1.3
  s) and `fsync` (2 to 3 s). The name comes last, by a rename that never
  goes over a file.
- **A copy says which workers had not finished** (table
  `framework_unfinished`, by name and count), read from the site's log at
  the copy's marker, or from a server's own index. The database does not
  hold it, and whoever restores has to know: a restore runs none, since a
  worker may have done its work after the copy was made. The table is
  taken out by the restore. It goes when a dispatch is a row
  (`docs/plans/workers-places-and-lost-work.md`).
- **A restore gives the copy a new lineage**, so the log beside it is
  nobody's, and it begins its own.
- **Refused by a restore**: a file that is damaged, that is not a site's,
  whose migrations are newer than the build's or cannot be read. One
  whose migration file was changed since is taken: the start says the
  cure, which is in the project.
- **It deletes nothing and stops anywhere.** Its note, `.restore-from`,
  is its lock, and says the file it was given and the folder it moves
  things into. The whole copy is `.restored` before anything is moved, so
  from then on the command needs nothing else. The note goes before the
  copy gets its name: the other way round, one stopped between the two
  would send the restored database aside.
- **The file may be the folder's own database**: the way on with every
  row and a new log, when the log is not its own.
- **The operator says what the copy is** (`--as=site` or `--as=trial`,
  owner 2026-12-29): a copy names the files of the site it was made of,
  and nothing but the operator knows whether that site runs still on the
  same bucket. No default, and a refusal that says what each word means.
  The word is written into the copy with the time
  (`framework_pack_restored`, `put_back_as`) before the copy has any name
  a start reads, so it goes with the database into every start, copy and
  backup, and the next restore writes its own over it. Its time is never
  before a name the copy holds, and the word counts only beside the time
  it was written with (`put_back_as_at_ms`), so a restore by a version
  that did not ask leaves none. What a copy that waits (`.restored`) is,
  it says itself: a start reads it there (`database_copy.put_back_as_read`,
  nothing written, no lock), and the note's word counts only while there
  is no copy. The command that ends a stopped restore with the copy's
  word writes nothing into it. With another word it makes the copy again
  of itself and puts it in the first one's place in one rename
  (`finish_over`), so ending adds no step that can be half done, and the
  command a text gives works with either word. Two restores into one
  folder are kept apart by the folder's own lock, held from the first
  step to the last: the note goes before the copy has its name.
  A row with no word is of a build that did not ask: taken for a trial,
  which loses no file, and said at every start. The word decides two
  things: what the eraser does (`src/dte/server_packs_erase.zig`,
  `waits`), and that a trial runs no cron and no worker but the ones its
  start names ("A trial runs nothing", below). Not the same as whose
  data it is (`framework_data`, above): a trial is a site's data too.

## What was weighed for a site's data

Designed 2026-12-27, after a trial on a clean machine lost saves in five ways: a
deployment that replaced the folder, a full disk whose advice was to delete a file, a
backup copied over a running database, a second server by another name, a clock years
ahead. Four rules came of it. A request that succeeds pays nothing. Nobody needs to know
which files there are, and no message says to delete, move or copy one: our own advice
had lost rows. A server that cannot keep its word stops giving it. After trouble a start
refuses, says why, and names one command.

Where the two reviewers and the design differed:

| Question | Chosen | Why |
|---|---|---|
| Once the files are gone, go on answering reads? | No | One state less, and a site that is down is noticed |
| A default place, `/var/lib`? Both reviewers wanted one | No, `--data` is required | It needs root, and in a container it is lost with the container. Which disk, and what is backed up, is the person's question |
| Backup as a rewrite (`VACUUM INTO`), or SQLite's own? | Its own, in one step | One moment, and saves go on beside it |
| Hold the old time when the clock jumps ahead? One reviewer: yes | No, it is said in the log | A machine that was paused jumps ahead and is right, and that is the common case |
| The last save's time in the database? | Yes, when the server's own log goes (`../plans/one-durable-thing.md`) | Until then the log has it |

What stays possible: a server killed before its copy is whole; a file as large written
over the database between two ticks; two machines on one shared disk that we do not know
as one; rows saved with a wrong time; all since the last backup when the disk is lost.

Not tried: the lock (`flock`) beside SQLite's own on btrfs and xfs.

## A trial runs nothing

A database with the word `trial`, or put back with no word, runs no cron
and no worker (owner, 2026-12-29). A start runs the ones `--run=<names>`
names, for that start only. Only a worker reaches outside, so this is
what keeps a copy of the site from charging its cards and mailing its
people with keys that were given to it by mistake.

- **Who decides.** `runs_read` in `src/main.zig`, before the server is
  made: the names are checked (`src/start_runs.zig`), then the word is
  read (`restored_strict`). A word that cannot be read refuses the start.
  The server is told once, before it is wired (`Server.Workers.runs_set`),
  and its own default is "nothing": a start that forgot to say sends no
  CALL.
- **Not written down.** Nothing of it is in the database or the log. A
  start without `--run` runs nothing, whatever the last one ran.
- **A cron not run** is off in the schedule (`cron.zig`, `off`): never
  due, never failed, no backoff, no record.
- **A worker not run** is dropped, not kept. Its dispatch is saved with
  its action, as on a site. At each poll (`not_run_end`; once a tick
  held its place for up to 10 ms, and a benchmark's orders were refused
  for room) each such dispatch is ended with `no_answer` and a reason that says why, through
  the log's own entry for a run that ended, and its failure action
  starts. Nothing waits for a later start: a worker named later runs
  only what is asked from then on. No failure record is written, since
  nothing failed; one log line a dispatch and a count in the metrics.
- **Bounded.** A failure action that asks for a worker not run is ended
  in a later tick, never in the same one, so a loop of them is one turn
  a tick and the pending index never fills from it.
- **No worker named, no worker process.** The sidecar's worker processes
  are not started at all.
- **Asserted** where a CALL is written (`dispatch_pending_workers`,
  `cron_run_send`, `cron_run_declare`) and in `runs_check`: a trial
  sends no CALL of a worker or cron that its start did not name.
- **Refused:** a name that is no cron or worker, a name twice, an empty
  name, and `--run` on a database that is not a trial (a site, or
  development data), each with what to write.

Not held back: what a page's own script calls from a browser, and what a
request handler does, which reaches nothing outside by the rules of a
handler.

## A start

The order in `server_run` (`src/main.zig`), and what a crash at each
step leaves:

1. **The lock**, `flock` on the database's own file: a link, a second
   mount and two containers on one volume reach the one file, and meet
   there. SQLite's locks are of another kind (`fcntl`) and do not meet
   it, so the `sqlite3` tool reads beside a server. Closing any
   descriptor of a file drops SQLite's locks on it, so this one is
   opened before SQLite opens the file and closed after it, and no other
   code of the server opens the file (`tidy_database_opens`). A file
   with a second hard link is refused: each name would have a `-wal` of
   its own. Close-on-exec, or a sidecar would keep it after the
   server's death; tried for a second, because io_uring keeps a killed
   process's files open for a moment.
2. **The database is opened and checked**: the record, the tables, and
   the foreign keys when no migration is pending. Reads only. Every
   refusal here changes nothing, which is why the connection is told not
   to move SQLite's `-wal` into the database when it closes.
3. **The port.** A taken one stops here, with nothing changed.
4. **SQLite's settings** (`settings` in `migrations.zig`:
   `synchronous`, `foreign_keys`, `ignore_check_constraints`,
   `secure_delete`, and
   `journal_mode` last, the only one that writes to the file), each set
   and then read back: SQLite answers a `journal_mode` it does not take
   with the mode it kept, and says nothing of the others. A database
   that does not take one is refused, unchanged. One in memory answers
   `memory`, which the tests use. **Then the write-ahead log** against the database's
   lineage and marker (`decision-wal-dispatch-crash.md`). Before the
   migrations: a log and a database that do not belong together are
   refused with the database as it was.
5. **The server, and its handlers.** The failure record, the trace
   file, the shared memory, and the processes of the handlers, of which
   one is ready before any table is changed
   ([the order of a start](decision-start-order.md)): a start that ends
   up to here has changed no table.
6. **The migrations**, each in one transaction with its record: foreign
   keys off (before BEGIN: inside a transaction the PRAGMA does
   nothing, and with them on the DROP of a table made again deletes or
   refuses its children), the file, the foreign keys checked, the
   record, COMMIT with `synchronous=FULL`, then the `-wal` given back. A
   crash leaves the database before or after one of them, never
   between, and the next start goes on from the record.
7. **Foreign keys on**, read back, and the handlers' statements allowed.
8. **The workers** that were unresolved end `no_answer`, and their
   failure actions run on the new tables, whose SQL they are.

When the second of two pending migrations fails, the first stays: each
is a transaction of its own. The old server then refuses the database as
newer than itself. Ship a risky one alone. It is the one start that fails
and has changed a table (`decision-start-order.md`, "What can still fail").

## Refused, and why

- **A database with tables and no record.** The server cannot tell what
  they are, and never guesses (TigerBeetle: a file that is not ours is
  not opened). No database of before 2026-12-25 was kept (owner), so
  there is no way in: a new one is made.
- **A newer database.** Down migrations are not written: they are code
  that runs once, on the day everything else has gone wrong. Going back
  is putting back the copy made before (`decision-production.md`).
- **`DEFERRABLE INITIALLY DEFERRED`.** A deferred violation fails the
  COMMIT and not its statement, after the operation is in the log, and a
  COMMIT that fails for anything but a full disk stops the server by
  design: one bad request would bring it down.
- **A file system or a file SQLite's write-ahead log does not work on**
  (a network's, one the server may not write): the start would have gone
  on in another mode, and said nothing (until 2026-12-25).
- **DDL in a handler, and every PRAGMA**, also one that only reads, and
  one read as a table (`pragma_table_info`): one that sets something
  acts on every later statement of the one connection, and the
  authorizer is not told which do. The framework's own statements are
  let through (`authorize` in `storage.zig`).
- **`schema apply`.** A file run by hand is what the record exists to
  prevent.

## A handler's SQL asks for no time and no randomness

Owner, 2026-12-16 (`docs/plans/syntax-audit.md`, section 8, ruling 1):
the adapter takes SQL's side effects away from the handle it gives a
phase. Built 2026-12-25, all of it in `src/dte/authorizer.zig`,
which the server and the build both ask.

**By name.** The authorizer denies `random`, `randomblob`,
`current_timestamp`, `current_date` and `current_time`, so the statement
is not prepared, at the build or by the server.

**The clock.** `date`, `time`, `datetime`, `julianday`, `unixepoch`,
`strftime` and `timediff` read the clock when a value says so: `'now'`,
`'subsec'`, or no value. The authorizer is told a function's name and not
its arguments, and the value may be a parameter's or a column's. All of
them ask one function of SQLite's, and that one the VFS. So the server
opens its database on SQLite's own file system with another clock
(`open`, `clock_read`). Asked by a handler's statement, it fails **and
keeps that it was asked**; whoever steps the statement (`step_result` in
`storage.zig`, the one place that does) then fails it, whatever SQLite
said.

Failing the clock alone is not enough: SQLite makes NULL of it with no
error, so a query would find no rows and a write would store NULL. Nor
is a list of functions put in SQLite's place: it would have to write
seven of them again, and would miss the eighth. What was asked is a fact
about the run, so it does not matter which function asked, what its
argument was made of, or that `coalesce` or `INSERT OR IGNORE` hid the
NULL.

A write that was refused may have run, with no time in it. It is in the
operation's transaction, which is rolled back, and `execute_raw` asserts
that there is one.

Who needs that clock: SQLite itself asks it only to time statements for
a profiler, which nothing sets. The framework's own statements are given
times as parameters. A migration and a worker's query are told the time.

**Randomness in a default.** SQLite does not ask the authorizer about the
functions of a column's default. `random` and `randomblob` are therefore
replaced on the connection by the server's own, which fail a handler's
statement and do what SQLite's do for a worker's.

**What a refusal gets**: the operation fails, nothing committed, and its
record says what to write (`SideEffect.words`): cause `query_failed` or
`write_refused`. A Zig handler's SQL stops the server, as its failed write
does: its `query` answers null for a row that is not there, and that may
not also mean this.

**A default in `schema.sql`** is refused at the build even when every
INSERT gives the column a value: the default would then never be used,
and the first INSERT that forgot it would fail at run time.

**Not held to it**: a worker's `db.query` (its run is not run again, and
its code may read the clock), and a migration (it runs once per database, and is not in the log). The
build finds a row a migration inserts with the time or a random value,
because `schema.sql`'s differs; it does not find an UPDATE that gives one
to the rows a real database holds.

**Not seen by the build**: `'now'`. A query that asks for it only for a
row it compares (`WHERE at > datetime('now')`) does not fail on an empty
table either: there it reads no clock.

**Still open**, none of them the clock or `random()`:

- the modifiers `'localtime'` and `'utc'`, which read the machine's time
  zone;
- `total_changes()`, which counts since the connection was opened;
- the rowid SQLite picks at random for a table that already holds the
  largest one, 9223372036854775807 (`INTEGER PRIMARY KEY` without
  `AUTOINCREMENT`).

`authorizer_test.zig` asks SQLite for its functions that are not
deterministic, and fails on one that nobody has looked at.

## A deleted row (2027-01-01)

A row that an application deletes, and a text that an update replaces,
is written over with zeros in the database's file: `secure_delete=ON`,
one of `settings`, and set as well on the connections of `backup`,
`restore` and `reset` that write. Without it the bytes stay until SQLite
puts something else there, and a backup copies them, because it copies
pages and not rows. It is no promise for every row: SQLite can leave a
stray copy of a few in the file, and so in a backup (below). Held by `src/deleted_row_test.zig`, which searches
the files' bytes.

Read in sqlite3.c, 3.49.2:

| | A row on a page that stays (`freeSpace`) | A page that is freed whole (`freePage2`): a long text, the last row of a page |
|---|---|---|
| `OFF` | Left | Left, and mostly not written at all |
| `FAST` | Zeros | Left, as with `OFF` |
| `ON` | Zeros | Zeros, and the page is written |

`FAST` costs no more writing because it leaves what would. A text of
more than about a page is what it leaves, so it does not do.

**What is still left**, and none of it is the setting's to end:

- **The server's log of saves, `site.db.wal`**: every value written, for
  ever. It is ruled to go (`docs/plans/one-durable-thing.md`).
- **SQLite's own log, `site.db-wal`**: a checkpoint copies its pages and
  does not clear them. They stay until later saves write over them,
  which on a quiet site may be never, or until the server stops, which
  ends the file. A server that is killed leaves it.
- **Backups made before**, and the folders a restore set aside. One that
  is put back brings the row back.
- **What was deleted before this setting**: `VACUUM` clears it.
- **A stray copy of a few rows.** When SQLite lays a page out anew
  (`rebuildPage`) it does not clear where the rows were, so a row
  deleted after it was moved may be left in its old place. Of 15,000
  rows deleted at random beside 10,000 that stay, 1 to 87 had left some
  of their bytes (without the setting, about 8,000). It is SQLite's to
  mend: what is inside a database engine is the work of who maintains
  it, and we carry no change of it (owner, 2027-01-01).

## Costs

- **Writing over what is deleted**: nothing that could be seen on a
  save, an update or the delete of a short row; the delete of a 20 kB
  text takes 73% longer, because its five pages are written. SQLite
  alone, one save a transaction, 100,000 rows with an index, microseconds,
  the median of 7 rounds with the range, off against on in turn: save
  41.5 (39.8-41.7) and 40.0 (39.8-41.6); update 26.5 (25.9-26.9) and 26.1
  (25.9-26.6); delete 38.1 (36.9-38.4) and 37.4 (36.9-38.9); the delete
  of 20 kB 68.7 (66.3-69.0) and 119.0 (118.2-124.7). Through the server,
  the reference shop in Zig, 128 connections creating products: 20,652
  saves a second (20,401-20,964) and 20,738 (20,343-21,413), the server's
  one thread 87% busy. Rows were counted after each. A rented
  Vultr voc-c-8c-16gb-150s-amd (AMD EPYC Genoa, 8 cores tested, Linux
  6.8, 2027-01-02); not production's plan.
- **The clock's watch**: two stores as a statement begins, one as it
  ends, one comparison at each step. The shortest statement (`SELECT 1`,
  prepared before) went from 110 ns to between 111 and 114; one by its
  key (330 ns), a write (1.2 µs) and a query of 1,000 rows (81 µs) moved
  less than two runs of one binary do (2026-12-25, a busy machine).
- **Foreign keys on each write**: nothing for a table without
  `REFERENCES`; about 0.2 µs per reference written (SQLite alone, in
  memory: 4 inserts in a transaction 7.70 µs off, 7.72 µs on; with 6
  references 7.78 µs and 8.94 µs).
- **Foreign keys at each start**: it reads every row that has a
  `REFERENCES`. 3 million order lines naming a million orders, 384 MiB
  on a SATA SSD: a start takes 1.4 s, and 2.5 to 3.4 s with nothing of
  the file in memory; with no rows, 6 ms (2026-12-25).
- **A table made again** needs about twice its size on the disk until
  the migration ends (3 million rows, 213 MiB: 215 MiB of `-wal`, 1.9 s).
- The CLI carries SQLite, for the build's two databases (about 1 MB).

## Not done

- SQL that a Zig handler names by a constant (`sql.orders.insert`) is not
  prepared by the build, nor are a Zig call's values counted: the scanner
  reads a handler's text and does not evaluate Zig. SQL written at the
  call is prepared.
- No copy of the database is made before a migration: the developer's
  backup is the way back, and the guide says so. An automatic one would
  cost the database's size and a pause at every deploy.

## The owner's rulings, 2026-12-25

Yes to all seven of these; each is one place in the code.

1. **The command**: `kissly reset`, and no other for the schema
   (`src/reset_command.zig`; `schema reset` until 2026-12-28).
2. **The file name**: `0001_name.sql`, and the first migration is the
   first schema, so `kissly new` writes it (`name_valid`).
3. **`dev` applies a migration when it is saved** and agrees with
   `schema.sql`. Its cost: a change to the file afterwards is refused.
4. **SQL refused in a migration**: every PRAGMA, temporary objects, a
   new column SQLite takes only on an empty table, `DEFERRABLE INITIALLY
   DEFERRED` (`authorize`, `empty_table_needed`, `references_check`).
5. **Column order is part of the agreement**, so a new column goes last
   in `schema.sql` (`objects_compare`).
6. **One server per database**, by a lock: a deploy that starts the new
   server before it stops the old one is refused (`database_lock.zig`).
7. **No copy is made before a migration.**

And on the tools for migrations:

- **Few primitives**: `schema.sql`, `migrations/`, `reset`. SQL files,
  the same for a project in any language.
- **No `migrate down`.** The way back is a copy, or the next migration.
- **No `migrate generate`.** The developer, or their AI, writes the SQL,
  and the build proves it. An error may show the statement it asks for.
- **The build runs the whole of it**: it finds what is missing, checks
  what is written and refuses what does not agree. Only applying a
  migration to a real database is the start's, because only the server
  has that database. A wish for a new command is first answered with a
  better build error.
- **An error gives what is needed to write the fix, and not the fix**:
  what differs, where, both sides, and the table as it is, for a reader
  who is often an AI. SQL is offered only where it is one small
  statement that was proved right: the `ADD COLUMN` of a forgotten
  column, run first, and its default given to a row
  (`migration_written`). Never a guess, never a query rewritten.
