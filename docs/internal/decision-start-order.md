# Decision: a start that fails has changed no table

2026-12-28. The code: `server_run`, `start_wait` and `tables_open` in
`src/main.zig`, `Processes.start_tick` in
`src/framework/server_processes.zig`. The test:
"a new version whose handlers do not load applies no migration" in
`src/project_tests_migrations.zig`. The reasoning it comes from is cause 2
of the fresh-machine findings (2026-12-28).

## What was wrong

A start applied the project's migrations and only then started the
handlers. A new version with a new table whose handlers did not load (a
key that is not set, a syntax the machine's Node does not know) left the
site down with its database already changed. The version before it then
refused that database as newer than itself, and the only way back was to
restore a backup and lose what was saved since.

So "go back" in the guide had two cases, and which one applied depended on
whether the failed version happened to carry a migration.

## What was decided

**Inside `start`, everything that can refuse for a reason known before
comes before the first change to a table.** The order:

1. What the person gave: the folder, the address, the key
   (`needs_check`), and the project's folder with the framework's package
   in it (`start_refusal.handlers_write`, where a check of Node's version
   belongs too).
2. The lock, the database opened and checked, the port, the bucket
   reached, SQLite's settings, the log against the database
   (`decision-database.md`, "A start", steps 1 to 4; unchanged).
3. The server itself: its memory, the failure record, the trace file,
   the shared memory and the socket of its processes.
4. **The handlers' processes are started, and one that answers requests
   is ready**: it loaded every handler file and its READY was checked
   (the protocol, the registry, that it is the process the server
   started). Until then the server ticks with `start_tick`, which pairs
   processes and does nothing else.
5. **The migrations** (`tables_open`), then the server's own statements
   and tables, the packed files' key, and the workers the log left
   unresolved.
6. The first visitor: the callers the kernel held since step 2 are
   accepted.

A start that ends in steps 1 to 4 has changed no table of the project's
and none of the record of its migrations: the version that ran before
starts on the data as it is. The last words of a start that ends for its
handlers say so.

Then one sentence holds in the guide: *a start that failed changed
nothing, so point the link back; a restore is needed only for a version
that ran.*

## The process that is tried is the one that is kept

Two shapes were weighed.

- **Load the handlers once to try them, then start the real process after
  the migrations.** Simple: a command that loads and exits. It costs every
  start a second load of the handlers (a fifth of a second to a second,
  and more on a small rented machine), in the time visitors are held. And
  it tries a process that is not the one that serves: another moment,
  another environment if the try is ever run by hand.
- **Start the real processes before the migrations and keep them.**
  Chosen. What was checked is what serves. An update waits no longer than
  before: the load and the migration are in the other order, and their sum
  is the same. Measured on the example with no migration pending, from the
  server's start to a visitor's first page, eleven starts each: 262 ms
  before and 273 ms after at the median, both between 220 and 350, so no
  difference that can be told from one start to the next.

The cost of keeping it: the server exists before its tables do. Its state
machine is made without reading the storage
(`StateMachine.init_before_tables`, and `revocations_load` after), and it
has a tick of its own for that time, which asserts that it accepts nobody
and has dispatched nothing. A worker's or a cron's CALL before the
migrations would run SQL written for the new tables on the old ones;
`start_tick` starts none, and the statements they would run are not made
until `Storage.ready`.

A process that is ready waits through the migrations. It holds no CALL and
has no time limit of its own; its READY was read, and the server reads its
socket again at its first tick.

## How long, and the limit

`first_start.zig`'s 30 s, unchanged, and now counted before the migrations
where it was counted after: a migration's minutes are never part of it. A
development server goes on at the first failure or at 10 s, as before:
there a start does not fail for its handlers, the developer saves a fix,
and the migration is applied in the meantime.

## What a start may still change before it is sure

Each is something the version before would have done itself, or accepts.

| What | Step | Why it is harmless |
|---|---|---|
| The lock on the database's file | 2 | Gone with the process |
| SQLite's `journal_mode` (WAL), written to the file | 2 | The same for every version of the framework |
| The mode of SQLite's files (`files_private`) | 2 | The same for every version |
| The log: entries that did not commit set aside to `<db>.wal.aside-...`, a torn end cut | 2 | Recovery does not depend on the project's tables; any version does the same, and what is set aside is kept |
| `--clock-is-right`: the last save's time in the log | 2 | The operator asked it, for that day |
| The failure record: made, a file of another shape moved aside, its room reserved | 3 | A diagnostic file; no version refuses it |
| A trace file (`--trace`) | 3 | A new file in the working directory |
| Shared memory and the socket, named by port | 3 | Not on a disk; the next server on the port replaces them |
| In development only: a database made when there is none | 2 | `--development` |

And after the migrations: "site" written in the database's mark, when it
said "development" and the server is started without `--development`
(`site_mark`), so that a start that failed leaves the mark as it was; the
table of revoked sessions made if it is not
there, the packed files' tables and key, and the entries that end the
workers the log left unresolved. Those entries were appended when the
shared memory was made (`wire_sidecar`); a start now makes it before the
tables, so they moved out of it and are appended by `tables_open`
(`Workers.recovered_end`): they say which tables their SQL is for
(`EntryHeader.migration`), and a start that fails appends none.

A state machine that was made before the tables has read no revoked
session. `StateMachine.set_time` asserts that it has by the time the
clock is first set, which is the server's first tick.

## What can still fail after the first table changed

- **A migration itself**, on the rows of the real database: the build ran
  it on an empty one. It rolls back whole. But of two pending migrations
  the first stays when the second fails (`decision-database.md`): that
  start failed and did change the tables. Not changed here, because one
  transaction for all of them reverses a recorded decision (a table made
  again is in SQLite's log whole); it is the owner's. Until then the
  guide's sentence carries the exception, and "ship a risky one alone".
- **The process dies, or the server is killed, between the migrations and
  the first visitor.** The handlers had loaded a moment before; the next
  start of the same version finds nothing to migrate and serves. This is
  a version that ran, in the guide's sense: going back from it needs the
  backup.
- **A handler that loads and then dies.** The same: the start succeeded.
  The supervisor starts the process again, and requests meanwhile get the
  failure page.
- **The database's files moved during the start** (`files_watch`), **the
  key of the packed files lost**. Both mean the data was damaged from
  outside, and no version would start on it.
- **A stop signal during a migration.** It ends the server at once, as
  before (the signal's handler is taken out for that time): the
  transaction rolls back, and the processes, which run no handler yet,
  see their socket close.

## The cases, one by one

- **Two starts at once.** The lock is first. The second is refused before
  it has a port, a process or a file.
- **An update, the port handed over.** Visitors are held by the kernel
  from the moment the port is the new server's, as before, and are
  accepted after the migrations. With the handlers' load at L and the
  migration at M: before, L was spent after M; now before it. The wait is
  the same. It could be shorter by what the load could overlap, which
  today is nothing: the processes are started after the bucket is reached
  and the failure record made, because their shared memory is the
  server's, which is made after those. Starting them before the bucket is
  asked would save a round trip to it on a site that packs files; not
  done here.
- **systemd starting it again and again.** Every failed start ends within
  the 30 s, says its reason in its last words, and has changed no table,
  however often it is repeated. It no longer runs the migration each time
  it is tried.
- **`dev`.** The same order. A development server does not end for its
  handlers, so the migration follows their first failure. `dev` learns the
  port before the migration now and asks for the handlers' state while it
  runs; no answer is read as "starting".
- **A project with only Zig handlers, or `--sidecar`.** Nothing to wait
  for: the tables follow step 3 directly. The refusals of step 3 are
  before the tables for them too, which they were not.
- **A project whose routes are all Zig and that has workers.** Its
  processes are started before the tables and not waited for, as before.
- **`check`, `restore`, `create`.** They start no handlers, and are not
  changed.

## Other places where a change comes before a refusal

Looked for on 2026-12-28, in every command. Not changed here; worst
first.

- **Two pending migrations, the second fails** (`migrations.migrate`):
  above. The one that breaks the guide's sentence.
- **`build` in the folder of a running server** (`cmd_build` in
  `cli.zig`): the generated files are replaced before the compile, so a
  compile that fails leaves a server binary that is not the build of the
  files beside it. `start` refuses it, and a running server refuses the
  next process it starts, until a build succeeds. The guide says to build
  each version in a folder of its own, which avoids it; making the
  toolchain ready first, and swapping after the compile, would remove it.
- **The packed files' tables and key** (`packs_wire`) are made after the
  migrations, and can be refused there: a full disk, or a key that was
  lost. The lost key needs a backup under any order; it could be read
  before the migrations.
- **`restore` over a restore that was stopped**
  (`restore_command.zig`): the older `.restored` is moved aside before
  the new copy is synced and renamed. A disk error between the two leaves
  the files in `.replaced-...` and a message that says nothing was
  changed. Nothing is lost.
- **The failure record moved aside** (`failure_record.Writer.open`): the
  name it is moved to depends on its size and header only, so a second
  file of the same shape moved aside writes over the first.
- **`new`**: a write that fails leaves a part of the folder, and the next
  try says that it exists.

Found sound: the log's start (`wal.open`: every refusal is before any
change, and what is set aside is copied first), `backup`, `create`.

## What was refused

- **Hold all migrations in one open transaction until the handlers are
  ready, and roll back if they are not.** No second order of steps, but
  the server would prepare statements and tick inside a write transaction
  of minutes, and a table made again needs foreign keys off, which cannot
  be set inside one.
- **Prove the migrations on a copy first (`try`).** It answers another
  question (does the migration pass on the real rows), needs the
  database's size in free room, and is a new word. Written down in the
  fresh-machine findings; it waits.
- **Start the processes before the lock or the port**, to gain the time
  of the database's check. Shared memory is named by port: a start that
  does not hold the port would replace a running server's.
- **Stop at the first failure of the handlers.** `decision-first-start.md`:
  at a machine's boot a dependency can be a few seconds late.
