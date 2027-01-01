# What Kissly promises about your database

Written from `src/database_guarantees.zig` by
`zig build scripts -- guarantees --page`. Change the list, not this page.

A promise is several claims. A claim holds when a test makes the mistake,
another shows that correct code still works, and an edit that breaks the
framework on purpose was caught by the first. What does not hold comes
first, with what to do until it does.

| | Held | In part | Open |
|---|---|---|---|
| The 35 promises | 14 | 18 | 3 |
| Their claims | 60 | 6 | 23 |
| The nine nobody can do without | 5 | 4 | 0 |
| Their claims | 24 | 2 | 5 |

The nine are 1, 3, 4, 5, 8, 10, 18, 20, 25. They are first in each part below.

## What does not hold today

### 3. A save goes in whole or not at all

**The time of the last save goes in with it, so that after a restart a new save's time is still later than every one before.**

- Today: After a restart the time of the last save is read from the server's own log. A database without its log, on a machine whose clock was set back, can give a save a time before an older one's.
- Until then: Keep the files beside the database with it, and leave the clock to the machine.
- Waits for: the time as a row of the database, when the log is removed.

### 8. All the rows given to one handler are of one moment

**No other program's save falls between them.**

- Today: Only when SQLite refuses the server the hold on its reads (another program has locked the whole database, the disk fails): the queries then read one by one, and another program's save can fall between two.
- Until then: Do not write to the database with another program while the server runs.
- Waits for: promise 2.

### 18. What was written is what is read

**Text that is not good UTF-8, put there by another program, is refused and not changed.**

- Today: A TypeScript handler is given it with each bad byte turned into the sign U+FFFD, and no word of it. A handler that saves what it read then saves the changed text.
- Until then: Make sure of the encoding of what you import into the database.
- Waits for: the TypeScript package: it is to refuse such text as it refuses a number it cannot hold.

### 18. What was written is what is read

**Nothing in your own process can change an answer on its way to the server.**

- Today: A native library with a fault, which writes where it may not, can very rarely hit an answer in the microseconds before the server reads it. A wrong value is then saved, and nobody is told. JavaScript itself cannot.
- Until then: Choose the native libraries your handlers load with care.
- Waits for: nothing: the owner accepted it (2026-12-30), as the same library can damage a value before any check sees it.

### 2. No other program writes to the database

**Another program's write is refused while a server runs.**

- Today: A write by another program, the `sqlite3` tool or a script, goes in. An action that is running can then save over it, because the server reads and saves as if it were alone.
- Until then: Stop the server before you change its database with anything else. Reading it is safe.
- Waits for: a design: it is not decided how another program is refused.

### 6. Saves happen one at a time, in the order of their times

**That holds over a restart.**

- Today: The last time is read from the server's own log at a start (promise 3 says what that means).
- Until then: Keep the files beside the database with it.
- Waits for: the time as a row of the database, when the log is removed.

### 9. What an action read is still true when it saves

**No other program saves between them either.**

- Today: It can, as promise 2 says. The action's save then goes over the other program's.
- Until then: Do not write to the database with another program while the server runs.
- Waits for: promise 2.

### 12. `db.query` that finds a second row fails

**The same in a handler written in Zig.**

- Today: There `query` gives the first of several rows, and nothing says that there were more.
- Until then: In a Zig handler, query by a key that is unique.
- Waits for: a change to the framework's Zig reads.

### 13. One statement cannot hold up the server for long

**The server stops a statement that runs too long.**

- Today: It does not. One slow query stops every visitor until it ends, and one that never ends stops the site until the server is killed.
- Until then: Give every column you search by an index, and try your queries on as many rows as you will have.
- Waits for: a way to stop a statement, whose cost for every other statement is measured first.

### 14. A handler's SQL reads no clock and draws no randomness

**Two functions whose answer depends on what ran before, `total_changes()` and `last_insert_rowid()`, and a row number SQLite draws at random when the numbers run out, are refused.**

- Today: They are not refused. A handler that uses them can give another answer when it is run again.
- Until then: Do not use them in a handler: count with `{ rows: n }`, and give your rows ids of your own.
- Waits for: both on the list of refused functions, and a rule for row numbers.

### 15. A handler's SQL does not depend on the machine's time zone or language

**SQL that asks for the machine's time zone is refused.**

- Today: `datetime(?1, 'unixepoch', 'localtime')` is allowed. The same request gives another page on a machine set to another zone.
- Until then: Do not write 'localtime' or 'utc' in SQL: keep times as they are given, and make them local in the page.
- Waits for: a check in the server and in the build of what a date function is given.

### 17. A list without ORDER BY has no promised order, and you are told so

**The build refuses a handler's list that has no ORDER BY.**

- Today: Nothing says so. The rows come in an order that looks right, and may come in another after a new index or a new version of SQLite.
- Until then: Write `ORDER BY` into every `db.queryAll`, with the key last, so that two equal rows have an order too.
- Waits for: the check in the build: what it asks for when two rows are equal is not decided.

### 23. A write that replaces a row in silence is refused

**The server refuses it too, for what the build does not read: SQL that a Zig handler keeps in a constant or in a function.**

- Today: It runs. The row it meets is deleted with its other columns, and `{ rows: 1 }` counts one row, as if nothing had been lost.
- Until then: In a TypeScript handler, nothing: the build reads every SQL. In a Zig handler, write the SQL at the call.
- Waits for: the build and the server asking one reader of SQL (step 5b of the plan).

### 23. A write that replaces a row in silence is refused

**`ON CONFLICT REPLACE` in `schema.sql` is refused.**

- Today: It is accepted, and every INSERT into that table then replaces a row in silence.
- Until then: Do not write it: use `ON CONFLICT ... DO UPDATE` in the handler.
- Waits for: step 5 of the plan.

### 24. `UNIQUE`, `CHECK`, `NOT NULL` and `REFERENCES` are enforced, and the one broken is named

**Its failure names which.**

- Today: SQLite says only `FOREIGN KEY constraint failed`. The failure has the write's SQL and not the reference.
- Until then: Read the SQL of the failure beside your `REFERENCES`.
- Waits for: the server asking SQLite which rows are broken.

### 26. Every statement fits the tables, and is given all its values, before the server runs

**That holds for SQL that a Zig handler keeps in a constant or in a function, and for a list of values with a spread in it.**

- Today: The build reads neither. A mistake in one is found when a visitor meets it.
- Until then: In a TypeScript handler, write the SQL and its values at the call.
- Waits for: the build reading them.

### 31. A start never makes a database by itself

**A server started on a path with no database is refused, unless it was told to make one.**

- Today: It makes a new, empty database and serves it. A path with a mistake in it looks like all your rows are gone.
- Until then: When a site starts empty, look at the path of its database first: the old one is still where it was.
- Waits for: the work on starts and backups, where it is decided.

### 32. `backup` and `restore`: one moment, checked, never over a live database

**A command takes a backup of one moment and checks it, and another puts it back.**

- Today: There is neither. A copy of the database's file made while the server runs can be missing the last saves.
- Until then: Stop the server and copy the database with every file beside it.
- Waits for: the work on starts and backups, where it is decided.

### 33. For each statement, the tables it reads and writes are known

**Also SQLite's own table of counters, `sqlite_sequence`.**

- Today: A page that reads it is not made again when a counter moves.
- Until then: Do not read `sqlite_sequence`: use `max(id)`.
- Waits for: the counters' table counted as written, or refused.

### 35. Every failure above can be made to happen in a test

**In the tests of your application, `check`, you can make them happen too.**

- Today: You cannot. `check` can make a worker fail, and not the database.
- Until then: Read what the failure page says of a save that failed: your handler is not run again.
- Waits for: a design of its own.

## What is not proved

The code does it, as far as reading it can say. Something that would show it is
not here yet.

### 3. A save goes in whole or not at all

**A worker an action asks for is started when its save went in, and never when it did not.**

- Today: After a kill, which workers were asked for is read from the server's own log, a file beside the database, and the tests of that go when the log does. A database put back without that file has forgotten its unfinished workers.
- Until then: Copy a database and put it back with every file beside it, with the server stopped.
- Waits for: the workers' rows in the database itself, which replace the log.

### 5. What was saved is there after the server is killed

**A power cut leaves the database whole, and takes at most the last seconds.**

- Today: A save is on the disk some seconds after its answer, not before it. When the machine loses power, saves that were answered in the last seconds can be gone. No test cuts the power.
- Until then: If a lost second matters, use storage that keeps what it was given when the machine stops (block storage of a cloud does), and take backups.
- Waits for: a test that throws away what was not yet on the disk.

### 8. All the rows given to one handler are of one moment

**No save of this server's falls between two queries of one handler.**

- Today: No test proves it. The server runs the queries of one handler one after the other, and does nothing else between them.
- Until then: Nothing to do: reading the code finds it right.
- Waits for: a comparison of the count of saves before and after a handler's queries, which goes into the server.

### 26. Every statement fits the tables, and is given all its values, before the server runs

**The build and the server refuse the same statements.**

- Today: The tests give the two different lists, and one difference is known: the server runs a `REPLACE` that the build refuses.
- Until then: In a TypeScript handler, nothing: the build reads every SQL.
- Waits for: one list of statements given to both, with the one reader of SQL (step 5b of the plan).

### 29. A migration happens whole, with its record, or not at all

**A server killed in the middle of one leaves it to the next start, which makes it whole.**

- Today: It holds, and is tested with a built project. Its break is not written: one run of that test builds a server.
- Until then: Nothing to do.
- Waits for: a break.

### 29. A migration happens whole, with its record, or not at all

**A start that ends because your handlers do not load has applied none: the version before it starts on the database as it is.**

- Today: It holds, and is tested with a built project: the test failed on the order a start had before (docs/internal/decision-start-order.md). Its break is not written: one run of that test builds a server four times.
- Until then: Nothing to do. Of two new migrations the first stays when the second fails: ship one you are unsure of alone.
- Waits for: a break.

### 29. A migration happens whole, with its record, or not at all

**A power cut in the middle of one leaves the old tables or the new ones.**

- Today: No test cuts the power. A migration is on the disk before the server goes on.
- Until then: Take a backup before a start that migrates.
- Waits for: a test that throws away what was not yet on the disk.

### 34. `check` runs your tests in seconds, each on a database of its own

**Each test starts with new tables, so what one saved is not seen by the next, and two runs say the same.**

- Today: It holds, and is tested with a built project. Its break is not written.
- Until then: Nothing to do.
- Waits for: a break.

### 34. `check` runs your tests in seconds, each on a database of its own

**They take seconds.**

- Today: No test holds it to a time.
- Until then: Nothing to do. Say so when your tests take longer.
- Waits for: a number, and what is measured by it.

## Every promise, and its proof

### 1. One server for one database, by any name: held (one of the nine)

- **held.** While a server runs, a second one started on the same database is refused. One that was killed leaves the database free.
  - the mistake: "database lock: held until its descriptor is closed, and not inherited" in `src/dte/database_lock.zig`
  - the mistake: "scaffolded project: one server per database, and one killed leaves it free" in `src/project_tests_migrations.zig`
  - correct code: "database lock: a start waits for the lock of a server that is ending" in `src/dte/database_lock.zig`
  - break: in `src/dte/database_lock.zig`, caught by "database lock: held until its descriptor is closed, and not inherited"
- **held.** A program the server starts does not hold the database after the server is gone.
  - the mistake: "database lock: held until its descriptor is closed, and not inherited" in `src/dte/database_lock.zig`
  - the mistake: "start: a process the server starts has none of its descriptors, and dies with it" in `src/integration_tests.zig`
  - correct code: "database lock: a start waits for the lock of a server that is ending" in `src/dte/database_lock.zig`
  - break: in `src/dte/database_lock.zig`, caught by "database lock: held until its descriptor is closed, and not inherited"
- **held.** A second server that reaches the database by another name, a link to its file or its folder or the folder mounted twice, is refused too.
  - the mistake: "start: one server on a database, by whatever name it is reached" in `src/integration_tests_data.zig`
  - the mistake: "database lock: another name of the file is refused, with a server on it or not" in `src/dte/database_lock.zig`
  - correct code: "database lock: a start waits for the lock of a server that is ending" in `src/dte/database_lock.zig`
  - break: in `src/dte/database_lock.zig`, caught by "database lock: another name of the file is refused, with a server on it or not"

### 2. No other program writes to the database: in part

- **open.** Another program's write is refused while a server runs.
  - as it is today: "commits: data_version marks every table when another connection commits" in `src/dte/storage.zig`
- **held.** When another program has written, every live page is made again, so none stays stale.
  - the mistake: "commits: data_version marks every table when another connection commits" in `src/dte/storage.zig`
  - the mistake: "commits: data_version that cannot be read marks every table, logged as it starts and ends" in `src/dte/storage.zig`
  - correct code: "commits: marked after COMMIT only; a rollback, or a death at COMMIT, marks nothing" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "commits: data_version marks every table when another connection commits"

### 3. A save goes in whole or not at all: in part (one of the nine)

- **held.** When one write of an action fails, none of its writes is kept: a request, an action a worker named, a cron.
  - the mistake: "failures: a request whose write breaks a CHECK: nothing applied, the constraint named" in `src/sim_sidecar_failures.zig`
  - the mistake: "sidecar: a write that fails rolls the request back and fails it" in `src/sim_sidecar_answers.zig`
  - the mistake: "failures: a named operation whose write breaks a CHECK: nothing applied, named" in `src/sim_sidecar_failures.zig`
  - the mistake: "cron: a run whose write breaks a CHECK applies nothing, its record names the constraint" in `src/sim_sidecar_cron.zig`
  - correct code: "handle answer: writes of more than 64 KiB commit whole" in `src/sim_sidecar_answers.zig`
  - break: in `src/dte/server.zig`, caught by "sidecar: a write that fails rolls the request back and fails it"
- **held.** A server killed between two writes of one save leaves neither.
  - the mistake: "guarantees: a process killed between two writes of a save leaves neither" in `src/database_guarantees_test.zig`
  - correct code: "guarantees: a save that was committed is there when its process is killed" in `src/database_guarantees_test.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a process killed between two writes of a save leaves neither"
- **held.** A sign-in, a sign-out or a revoke goes in with the action's writes, or not at all.
  - the mistake: "sessions: a revoke whose transaction fails revokes nobody" in `src/sim_sidecar_sessions.zig`
  - the mistake: "sessions: a write that fails sets no session; a new visitor still gets its cookie" in `src/sim_sidecar_sessions.zig`
  - correct code: "sessions: a revoke ends the user's cookies; the next request names nobody, rewritten" in `src/sim_sidecar_sessions.zig`
  - break: in `src/dte/server.zig`, caught by "sessions: a revoke whose transaction fails revokes nobody"
- **in part.** A worker an action asks for is started when its save went in, and never when it did not.
  - the mistake: "worker: a handle that fails dispatches nothing, whatever its RESULT carries" in `src/sim_sidecar_workers.zig`
  - the mistake: "worker: a marker the database refuses fails the request, and nothing is dispatched" in `src/sim_sidecar_workers.zig`
  - correct code: "worker: the operation a run names reads the rows as they are, and its entry resolves it" in `src/sim_sidecar_workers.zig`
- **open.** The time of the last save goes in with it, so that after a restart a new save's time is still later than every one before.
  - as it is today: "mutation time: after a restart the first write's is after every one the log holds" in `src/sim_sidecar_mutation_time.zig`

### 4. "Saved" is said only when it is, and "nothing was changed" only when nothing was: held (one of the nine)

- **held.** When the database refuses to finish a request's save, and not for want of room, the server stops. The visitor's connection closes with no answer: never "saved", and never "nothing was changed", which nobody knows then.
  - the mistake: "guarantees: a request whose COMMIT returns an error is not answered, and the server stops" in `src/sim_sidecar_guarantees.zig`
  - the mistake: "saves: a COMMIT the disk refuses is never answered, and the next start has what was saved" in `src/integration_tests_saves.zig`
  - correct code: "guarantees: a request whose COMMIT succeeds is answered" in `src/sim_sidecar_guarantees.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a request whose COMMIT returns an error is not answered, and the server stops"
- **held.** The same for the action a worker's run ends with: the server stops, and the run is not taken as done.
  - the mistake: "guarantees: an action a worker's run named whose COMMIT returns an error stops the server" in `src/sim_sidecar_guarantees.zig`
  - correct code: "guarantees: an action a worker's run named whose COMMIT succeeds is resolved" in `src/sim_sidecar_guarantees.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: an action a worker's run named whose COMMIT returns an error stops the server"
- **held.** The same for a cron's run: the server stops, and the run is not taken as done.
  - the mistake: "guarantees: a cron's run whose COMMIT returns an error stops the server" in `src/sim_sidecar_guarantees.zig`
  - correct code: "guarantees: a cron's run whose COMMIT succeeds is saved" in `src/sim_sidecar_guarantees.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a cron's run whose COMMIT returns an error stops the server"
- **held.** When the disk has no room for a save, nothing of it is kept, the answer says that nothing was changed, and the server goes on.
  - the mistake: "saves: no room for a log entry or a COMMIT: nothing is saved, and the site goes on" in `src/sim_sidecar_saves.zig`
  - the mistake: "room: a disk that is full under the saves themselves ends no server, and loses none" in `src/integration_tests_room.zig`
  - correct code: "room: under 64 MB saves are refused and pages answered; at 128 MB they go on" in `src/integration_tests_room.zig`
  - break: in `src/dte/server.zig`, caught by "saves: no room for a log entry or a COMMIT: nothing is saved, and the site goes on"
- **held.** When a write is refused, the answer says that nothing was changed, and nothing was.
  - the mistake: "sidecar: a write that fails rolls the request back and fails it" in `src/sim_sidecar_answers.zig`
  - the mistake: "failures: a request whose write breaks a CHECK: nothing applied, the constraint named" in `src/sim_sidecar_failures.zig`
  - correct code: "handle answer: a write held to its rows: the count said commits, another fails it all" in `src/sim_sidecar_answers.zig`
  - break: in `src/dte/server.zig`, caught by "sidecar: a write that fails rolls the request back and fails it"
- **held.** When the save went in and its page could not be made, the answer says that it was saved.
  - the mistake: "native page: a page over the limit of the engine's call says the writes were saved" in `src/sim_sidecar_native.zig`
  - correct code: "native page: a mutation that changed nothing, its page over the limit, has failed" in `src/sim_sidecar_native.zig`
  - break: in `src/dte/server.zig`, caught by "native page: a page over the limit of the engine's call says the writes were saved"

### 5. What was saved is there after the server is killed: in part (one of the nine)

- **held.** Every save that was answered is there when the server is killed right after the answer and started again.
  - the mistake: "saves: a server killed right after its answers has every save it answered" in `src/integration_tests_saves.zig`
  - correct code: "saves: a server that is not killed has every save it answered" in `src/integration_tests_saves.zig`
  - break: in `src/dte/storage.zig`, caught by "saves: a server killed right after its answers has every save it answered"
- **held.** SQLite's settings that this rests on are set at each start and read back. A database that will not take them is refused.
  - the mistake: "settings: one SQLite answers otherwise for is refused by its name" in `src/dte/migrations_test.zig`
  - the mistake: "settings: refused, a database that cannot have SQLite's write-ahead log" in `src/dte/migrations_test.zig`
  - the mistake: "settings: refused, a database another program reads in another mode" in `src/dte/migrations_test.zig`
  - correct code: "migrations: a new database is made from schema.sql, with every migration recorded" in `src/dte/migrations_test.zig`
  - break: in `src/dte/migrations.zig`, caught by "settings: one SQLite answers otherwise for is refused by its name"
- **open.** A power cut leaves the database whole, and takes at most the last seconds.

### 6. Saves happen one at a time, in the order of their times: in part

- **held.** An action that saves reads its rows after the save before it has finished, so no save is written over by one that did not see it.
  - the mistake: "mutation turn: a second mutation's rows are not read while the first is in flight" in `src/sim_sidecar_concurrency.zig`
  - the mistake: "mutation turn: on two round trips the second mutation waits in its slot" in `src/sim_sidecar_concurrency.zig`
  - the mistake: "mutation turn: first trips that return in reverse: the turn goes in the order of the times" in `src/sim_sidecar_concurrency.zig`
  - correct code: "mutation turn: a read does not wait for a mutation in flight" in `src/sim_sidecar_concurrency.zig`
  - correct code: "concurrent: two-slot mutations both succeed" in `src/sim_sidecar_concurrency.zig`
  - break: in `src/dte/server_mutations.zig`, caught by "mutation turn: a second mutation's rows are not read while the first is in flight"
- **held.** Each save has a later time than the one before it, also when the clock is set back. Only a person can say otherwise, of a last save more than an hour ahead of the clock: `start --clock-is-right`.
  - the mistake: "mutation time: with the clock set back every write's is after the last, a read's is not" in `src/sim_sidecar_mutation_time.zig`
  - the mistake: "mutation time: an action a worker's run submitted, and a cron's run, go forward too" in `src/sim_sidecar_mutation_time.zig`
  - correct code: "mutation time: a mutation that does not commit leaves the last one's time" in `src/sim_sidecar_mutation_time.zig`
  - break: in `src/dte/server.zig`, caught by "mutation time: with the clock set back every write's is after the last, a read's is not"
- **open.** That holds over a restart.
  - as it is today: "mutation time: after a restart the first write's is after every one the log holds" in `src/sim_sidecar_mutation_time.zig`

### 7. A failure is given its true cause: held

- **held.** A start that cannot use its database says why: a full disk, a lock, a file it may not write, a file that is no database, rows a migration does not allow.
  - the mistake: "sqlite: each fault of the disk is told apart, and none is made of the SQL's" in `src/dte/sqlite.zig`
  - the mistake: "data: damaged, not a database and not writable are told apart, and nothing is changed" in `src/integration_tests_data.zig`
  - the mistake: "migrations: refused, a full disk, which says how much room a rebuild needs" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, a database another program has locked" in `src/dte/migrations_test.zig`
  - the mistake: "settings: refused, a database the server may not write" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, a file that is no database" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, a migration the rows do not allow, rolled back whole" in `src/dte/migrations_test.zig`
  - correct code: "migrations: a new database is made from schema.sql, with every migration recorded" in `src/dte/migrations_test.zig`
  - correct code: "migrations: a database that is behind gets what is missing, one after the other" in `src/dte/migrations_test.zig`
  - break: in `src/dte/sqlite.zig`, caught by "sqlite: each fault of the disk is told apart, and none is made of the SQL's"
  - break: in `src/dte/sqlite.zig`, caught by "migrations: refused, a database another program has locked"
- **held.** While it serves, a write that breaks a rule of your schema is reported as your application's, with the rule's name and the SQL.
  - the mistake: "failures: a request whose write breaks a CHECK: nothing applied, the constraint named" in `src/sim_sidecar_failures.zig`
  - the mistake: "execute_raw: a refused write says what SQLite said, which write, and its SQL" in `src/dte/storage.zig`
  - correct code: "failures: a request that succeeds is not recorded, and has no reference" in `src/sim_sidecar_failures.zig`
  - break: in `src/dte/storage.zig`, caught by "failures: a request whose write breaks a CHECK: nothing applied, the constraint named"
- **held.** While it serves, a query or a write that met a full disk, another program's lock, or a damaged file or failing disk is reported as that, with SQLite's words, and not as your application's mistake.
  - the mistake: "failures: a save that cannot be made is told by SQLite's own code, and nothing remains" in `src/sim_sidecar_failures.zig`
  - the mistake: "guarantees: a write the full disk refuses is the disk's, not the application's" in `src/database_guarantees_test.zig`
  - the mistake: "guarantees: a damaged file is the database's fault, in a query and in a write" in `src/database_guarantees_test.zig`
  - correct code: "failures: a request whose write breaks a CHECK: nothing applied, the constraint named" in `src/sim_sidecar_failures.zig`
  - correct code: "failures: a named operation that meets a locked database is sent again, and commits" in `src/sim_sidecar_failures.zig`
  - break: in `src/dte/sqlite.zig`, caught by "guarantees: a write the full disk refuses is the disk's, not the application's"
  - break: in `src/dte/sqlite.zig`, caught by "failures: a save that cannot be made is told by SQLite's own code, and nothing remains"
  - break: in `src/dte/sqlite.zig`, caught by "guarantees: a damaged file is the database's fault, in a query and in a write"
  - break: in `src/dte/failure_record.zig`, caught by "failures: a save that cannot be made is told by SQLite's own code, and nothing remains"

### 8. All the rows given to one handler are of one moment: in part (one of the nine)

- **open.** No save of this server's falls between two queries of one handler.
- **in part.** No other program's save falls between them.
  - the mistake: "guarantees: another program's save does not fall between two queries of one handler" in `src/database_guarantees_test.zig`
  - correct code: "guarantees: another program's save does not fall between two queries of one handler" in `src/database_guarantees_test.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: another program's save does not fall between two queries of one handler"

### 9. What an action read is still true when it saves: in part

- **held.** No other action of this server's saves between an action's reads and its save.
  - the mistake: "mutation turn: a second mutation's rows are not read while the first is in flight" in `src/sim_sidecar_concurrency.zig`
  - the mistake: "mutation turn: on two round trips the second mutation waits in its slot" in `src/sim_sidecar_concurrency.zig`
  - correct code: "mutation turn: a read does not wait for a mutation in flight" in `src/sim_sidecar_concurrency.zig`
  - break: in `src/dte/server_mutations.zig`, caught by "mutation turn: a second mutation's rows are not read while the first is in flight"
- **open.** No other program saves between them either.
  - as it is today: "commits: data_version marks every table when another connection commits" in `src/dte/storage.zig`

### 10. A read cannot write: held (one of the nine)

- **held.** The build refuses a prefetch whose SQL is not a SELECT, a worker's too, where the SQL is written in the handler itself.
  - the mistake: "sql: read in any quote, escapes decoded, against what its phase may run" in `src/annotation_handle_checks_test.zig`
  - the mistake: "worker reads: each a SELECT written out as one string literal" in `src/annotation_scanner_worker_test.zig`
  - correct code: "sql: written out where it is run, as a string or a template with no ${}" in `src/annotation_handle_checks_test.zig`
  - break: in `src/annotation_sql.zig`, caught by "sql: read in any quote, escapes decoded, against what its phase may run"
- **held.** The server refuses a query that writes, however it got past the build: a write that returns rows, one behind WITH, one in a helper.
  - the mistake: "guarantees: a query that writes is refused by the server, in every form, a worker's too" in `src/database_guarantees_test.zig`
  - the mistake: "query_raw: rejects write statement" in `src/dte/storage.zig`
  - correct code: "query_raw: single row round trip" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a query that writes is refused by the server, in every form, a worker's too"

### 11. A list has a limit, a fixed number in the SQL: held

- **held.** The build refuses a list without a fixed LIMIT.
  - the mistake: "limit: a list without one is refused in a prefetch, a cron's and a worker" in `src/annotation_query_limit.zig`
  - the mistake: "limit: none of the statement's own" in `src/annotation_query_limit.zig`
  - the mistake: "limit: not a number, and which part" in `src/annotation_query_limit.zig`
  - correct code: "limit: the statement's own, a number" in `src/annotation_query_limit.zig`
  - break: in `src/annotation_query_limit.zig`, caught by "limit: a list without one is refused in a prefetch, a cron's and a worker"
  - break: in `src/annotation_query_limit.zig`, caught by "limit: none of the statement's own"
- **held.** A list that does not fit fails. It is never cut short in silence.
  - the mistake: "query_raw: mode all returns every row, bounded by the buffer" in `src/dte/storage.zig`
  - the mistake: "values: rows that do not fit the CALL fail a two-trip prefetch whole" in `src/sim_sidecar_sql_values.zig`
  - the mistake: "values: rows that do not fit a one-trip CALL send no rows of the query" in `src/sim_sidecar_sql_values.zig`
  - correct code: "query_raw: multiple rows (mode all)" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "query_raw: mode all returns every row, bounded by the buffer"

### 12. `db.query` that finds a second row fails: in part

- **held.** In a request, a cron, a worker and an action a worker named, a `db.query` that finds two rows fails, and the failure says which query.
  - the mistake: "statement cache: a run is ended however it goes" in `src/dte/statement_cache_test.zig`
  - the mistake: "failures: a two-trip query for one row that finds two fails the request, not its handle" in `src/sim_sidecar_failures.zig`
  - the mistake: "failures: a one-trip query for one row that finds two is not run again in two trips" in `src/sim_sidecar_failures.zig`
  - the mistake: "failures: a submitted operation's query for one row that finds two fails it" in `src/sim_sidecar_failures.zig`
  - the mistake: "cron: a query for one row that finds two fails the run before its handle, and backs off" in `src/sim_sidecar_cron.zig`
  - the mistake: "WorkerDispatch: a read of one row that finds two fails; a list may hold any number" in `src/dte/worker_dispatch.zig`
  - correct code: "query_raw: single row round trip" in `src/dte/storage.zig`
  - correct code: "query_raw: empty result returns 0 rows" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "statement cache: a run is ended however it goes"
- **open.** The same in a handler written in Zig.
  - as it is today: "guarantees: a Zig query for one row gives the first of two" in `src/database_guarantees_test.zig`

### 13. One statement cannot hold up the server for long: open

- **open.** The server stops a statement that runs too long.

### 14. A handler's SQL reads no clock and draws no randomness: in part

- **held.** SQL that asks for the time or for randomness is refused when it runs, wherever it does so: in the statement, in a value it is given, in a column's default, a view or a trigger.
  - the mistake: "side effects: each function refused by name, in a query and in a write" in `src/dte/authorizer_test.zig`
  - the mistake: "side effects: 'now' is an error in every date function, however it arrives" in `src/dte/authorizer_test.zig`
  - the mistake: "side effects: a default, a trigger and a foreign key's action are the statement's" in `src/dte/authorizer_test.zig`
  - the mistake: "SQL that asks for the time or for randomness fails the action, nothing committed" in `src/sim_sidecar_sql_values.zig`
  - the mistake: "side effects: every function SQLite does not call deterministic has been looked at" in `src/dte/authorizer_test.zig`
  - correct code: "side effects: what gives one answer each time is allowed" in `src/dte/authorizer_test.zig`
  - correct code: "side effects: the connection's random and randomblob are SQLite's for a worker" in `src/dte/authorizer_test.zig`
  - break: in `src/dte/authorizer.zig`, caught by "side effects: every function SQLite does not call deterministic has been looked at"
  - break: in `src/dte/authorizer.zig`, caught by "side effects: 'now' is an error in every date function, however it arrives"
- **held.** The build refuses the ones it can read: `random()` and `CURRENT_TIMESTAMP` in a handler, and not in a worker.
  - the mistake: "queries: each statement SQLite cannot prepare, and what is said of it" in `src/annotation_queries_test.zig`
  - correct code: "queries: SQL the server runs is not refused" in `src/annotation_queries_test.zig`
  - break: in `src/annotation_queries.zig`, caught by "queries: each statement SQLite cannot prepare, and what is said of it"
- **open.** Two functions whose answer depends on what ran before, `total_changes()` and `last_insert_rowid()`, and a row number SQLite draws at random when the numbers run out, are refused.
  - as it is today: "guarantees: total_changes and last_insert_rowid are answered to a handler" in `src/database_guarantees_test.zig`

### 15. A handler's SQL does not depend on the machine's time zone or language: in part

- **open.** SQL that asks for the machine's time zone is refused.
  - as it is today: "guarantees: SQL may ask for the machine's time zone" in `src/database_guarantees_test.zig`
- **held.** Upper and lower case, `LIKE` and the order of text do not follow the machine's language.
  - the mistake: "guarantees: case and order of text are the same in every language" in `src/database_guarantees_test.zig`
  - correct code: "query_raw: each value has its own type" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: case and order of text are the same in every language"

### 16. The same rows sort and compare the same on every machine: held

- **held.** Rows sort in one order everywhere: null, then numbers, then text by its bytes, then bytes.
  - the mistake: "guarantees: rows of mixed values sort in one order, text by its bytes" in `src/database_guarantees_test.zig`
  - correct code: "guarantees: a column with NOCASE sorts without case" in `src/database_guarantees_test.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: rows of mixed values sort in one order, text by its bytes"

### 17. A list without ORDER BY has no promised order, and you are told so: in part

- **open.** The build refuses a handler's list that has no ORDER BY.
  - as it is today: "queries: SQL the server runs is not refused" in `src/annotation_queries_test.zig`
- **held.** `check` refuses a test that expects several rows from SQL without ORDER BY.
  - the mistake: "check: what the project does not have is refused, at its place" in `src/check_before.zig`
  - correct code: "check: a test of what the project has is let through" in `src/check_before.zig`
  - break: in `src/check_before.zig`, caught by "check: what the project does not have is refused, at its place"

### 18. What was written is what is read: in part (one of the nine)

- **held.** Whole numbers of 64 bits, numbers with a fraction, text with a zero byte, empty text, bytes, no bytes and null are read from the database as they were written.
  - the mistake: "guarantees: every value read is the value written, at its extremes" in `src/database_guarantees_test.zig`
  - the mistake: "query_raw: each value has its own type" in `src/dte/storage.zig`
  - correct code: "query_raw: a value of cell_value_max is read whole; one byte more fails the query" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: every value read is the value written, at its extremes"
  - break: in `src/dte/storage.zig`, caught by "guarantees: every value read is the value written, at its extremes"
- **open.** Text that is not good UTF-8, put there by another program, is refused and not changed.
  - as it is today: "guarantees: text that is not UTF-8 leaves the server as it is" in `src/database_guarantees_test.zig`
- **open.** Nothing in your own process can change an answer on its way to the server.
  - as it is today: "not caught: a stray write into the answer's data after the copy is taken as the answer" in `src/dte/shm_process.zig`

### 19. A number the language cannot hold is refused, never rounded: held

- **held.** A whole number past 2^53 given to or by a TypeScript handler fails the action, and the failure names it.
  - the mistake: "the whole number ${value} is refused, exactly named" in `packages/ts/test/rows_test.ts`
  - the mistake: "scaffolded project: a whole number JavaScript would round is refused, never rounded" in `src/project_tests_whole_numbers.zig`
  - correct code: "the whole number ${value} is read" in `packages/ts/test/rows_test.ts`
  - correct code: "as text it is read whole" in `packages/ts/test/rows_test.ts`
  - break: in `packages/ts/src/serde.ts`, caught by "the whole number ${value} is refused, exactly named"

### 20. A value is never pasted into SQL: held (one of the nine)

- **held.** The build refuses SQL that is not written out as one text at the call, in a handler and in a worker.
  - the mistake: "sql: a constant, a join, a template with ${}, a tag or a call is refused at it" in `src/annotation_handle_checks_test.zig`
  - the mistake: "worker reads: each a SELECT written out as one string literal" in `src/annotation_scanner_worker_test.zig`
  - correct code: "sql: written out where it is run, as a string or a template with no ${}" in `src/annotation_handle_checks_test.zig`
  - break: in `src/annotation_sql.zig`, caught by "sql: a constant, a join, a template with ${}, a tag or a call is refused at it"
- **held.** A value given as a parameter is never read as SQL, whatever is in it.
  - the mistake: "guarantees: a value made to look like SQL is stored as text, and runs nothing" in `src/database_guarantees_test.zig`
  - correct code: "query_raw: single row round trip" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a value made to look like SQL is stored as text, and runs nothing"
- **held.** A handler may not give its `db` away, so every SQL it runs is seen: the build refuses `db` as an argument, under another name or in a value.
  - the mistake: "db use: each way `db` leaves the function it is given to" in `src/annotation_database_use_test.zig`
  - the mistake: "db use: the parameter is the one name `db`" in `src/annotation_database_use_test.zig`
  - the mistake: "db use: a call whose SQL is not found" in `src/annotation_database_use_test.zig`
  - correct code: "db use: what is no use of the parameter" in `src/annotation_database_use_test.zig`
  - break: in `src/annotation_database_use.zig`, caught by "db use: each way `db` leaves the function it is given to"
- **held.** A worker may not give its `db` away, so every read of its is seen.
  - the mistake: "worker reads: db is only called, so every read is one the build sees" in `src/annotation_scanner_worker_test.zig`
  - correct code: "worker reads: through a second parameter named db" in `src/annotation_scanner_worker_test.zig`
  - break: in `src/annotation_body_checks.zig`, caught by "worker reads: db is only called, so every read is one the build sees"

### 21. The limits hold: the SQL, a value, a row, the rows of an answer: held

- **held.** What is over a limit is refused whole, and what is at it goes through: the SQL of a statement, the writes of an action, a value.
  - the mistake: "handle answer: SQL over the limit is refused; SQL at the limit is applied" in `src/sim_sidecar_answers.zig`
  - the mistake: "handle answer: more writes than the limit are refused, the limit is applied" in `src/sim_sidecar_answers.zig`
  - the mistake: "values: a value at the limit reaches a one-trip CALL whole; over it, no rows are sent" in `src/sim_sidecar_sql_values.zig`
  - correct code: "values: one of 65,535 bytes a handle answer wrote reaches a two-trip prefetch whole" in `src/sim_sidecar_sql_values.zig`
  - break: in `src/dte/sidecar_answer.zig`, caught by "handle answer: more writes than the limit are refused, the limit is applied"
- **held.** A row of too many columns, or a column with too long a name, fails its query.
  - the mistake: "query_raw: columns the row format cannot carry fail the query" in `src/dte/storage.zig`
  - the mistake: "values: columns the row format cannot carry fail a two-trip prefetch" in `src/sim_sidecar_sql_values.zig`
  - correct code: "query_raw: single row round trip" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "query_raw: columns the row format cannot carry fail the query"

### 22. `{ rows: n }` counts the rows the write matched: held

- **held.** A write that says a count and matches another number of rows fails the action, and nothing is saved.
  - the mistake: "handle answer: a write held to its rows: the count said commits, another fails it all" in `src/sim_sidecar_answers.zig`
  - correct code: "statement cache: a write's rows count a kept write's own rows" in `src/dte/statement_cache_test.zig`
  - break: in `src/dte/storage.zig`, caught by "handle answer: a write held to its rows: the count said commits, another fails it all"
- **held.** The build refuses a write that can miss and does not say its rows.
  - the mistake: "rows: options that do not say them, refused at the options" in `src/annotation_handle_checks_test.zig`
  - the mistake: "rows: what is written out and is no count, refused at the count" in `src/annotation_handle_checks_test.zig`
  - the mistake: "call shape: a write takes its options after its list" in `src/annotation_call_shape_test.zig`
  - correct code: "rows: a write that can miss says its rows, a whole number or "any"" in `src/annotation_handle_checks_test.zig`
  - break: in `src/annotation_handle_checks.zig`, caught by "rows: options that do not say them, refused at the options"
- **held.** A write that sets the value a row already has counts that row.
  - the mistake: "guarantees: a write that sets the value a row has already counts the row" in `src/database_guarantees_test.zig`
  - correct code: "execute_raw: the rows SQLite counts, for each form of write" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a write that sets the value a row has already counts the row"

### 23. A write that replaces a row in silence is refused: in part

- **held.** The build refuses `REPLACE` and `INSERT OR REPLACE` written in a handler.
  - the mistake: "sql: read in any quote, escapes decoded, against what its phase may run" in `src/annotation_handle_checks_test.zig`
  - correct code: "sql: written out where it is run, as a string or a template with no ${}" in `src/annotation_handle_checks_test.zig`
  - break: in `src/annotation_sql.zig`, caught by "sql: read in any quote, escapes decoded, against what its phase may run"
- **open.** The server refuses it too, for what the build does not read: SQL that a Zig handler keeps in a constant or in a function.
  - as it is today: "execute_raw: the rows SQLite counts, for each form of write" in `src/dte/storage.zig`
- **open.** `ON CONFLICT REPLACE` in `schema.sql` is refused.
  - as it is today: "guarantees: ON CONFLICT REPLACE in the tables replaces a row, and one row is counted" in `src/database_guarantees_test.zig`

### 24. `UNIQUE`, `CHECK`, `NOT NULL` and `REFERENCES` are enforced, and the one broken is named: in part

- **held.** A write that breaks a `CHECK` or a `UNIQUE` fails, and the failure names it.
  - the mistake: "failures: a request whose write breaks a CHECK: nothing applied, the constraint named" in `src/sim_sidecar_failures.zig`
  - the mistake: "execute_raw: a refused write says what SQLite said, which write, and its SQL" in `src/dte/storage.zig`
  - correct code: "handle answer: writes of more than 64 KiB commit whole" in `src/sim_sidecar_answers.zig`
  - break: in `src/dte/storage.zig`, caught by "failures: a request whose write breaks a CHECK: nothing applied, the constraint named"
- **held.** The same for a `NOT NULL`.
  - the mistake: "guarantees: a NOT NULL broken by a write is refused, and its column named" in `src/database_guarantees_test.zig`
  - correct code: "execute_raw: insert and verify" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a NOT NULL broken by a write is refused, and its column named"
- **held.** A write that breaks a `REFERENCES` fails.
  - the mistake: "ready: foreign keys are checked, whatever a handler asks" in `src/dte/storage.zig`
  - the mistake: "migrations: refused, rows whose foreign key names no row, at a start and in a migration" in `src/dte/migrations_test.zig`
  - correct code: "tables: ON DELETE CASCADE writes the child table" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "ready: foreign keys are checked, whatever a handler asks"
- **open.** Its failure names which.
  - as it is today: "guarantees: a broken REFERENCES is refused with no name" in `src/database_guarantees_test.zig`
- **held.** A `REFERENCES` that is checked only at the end of a save is refused by the build, since the server could not refuse one write for it.
  - the mistake: "a project's tables: what the build refuses, and what it does not" in `src/annotation_migrations_test.zig`
  - correct code: "a project's tables: both shops of this repository agree with their migrations" in `src/annotation_migrations_test.zig`
  - break: in `src/annotation_migrations.zig`, caught by "a project's tables: what the build refuses, and what it does not"

### 25. A handler cannot end the save, change a table or a setting, or touch the framework's tables: held (one of the nine)

- **held.** SQL that begins, ends or divides a save (`COMMIT`, `ROLLBACK`, `SAVEPOINT`) is refused, as a write and as a query.
  - the mistake: "guarantees: no statement of a handler begins, ends or divides its save" in `src/database_guarantees_test.zig`
  - the mistake: "failures: a write whose conflict clause is ROLLBACK ends the transaction; nothing remains" in `src/sim_sidecar_failures.zig`
  - correct code: "execute_raw: insert and verify" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: no statement of a handler begins, ends or divides its save"
- **held.** SQL that makes, changes or drops a table, or a setting of SQLite, is refused.
  - the mistake: "authorizer: a handler's SQL makes, changes and drops no table" in `src/dte/storage.zig`
  - the mistake: "authorizer: a handler's SQL runs no PRAGMA, one that reads or one read as a table" in `src/dte/storage.zig`
  - the mistake: "queries: the server's refusals are the build's" in `src/annotation_queries.zig`
  - correct code: "execute_raw: insert and verify" in `src/dte/storage.zig`
  - break: in `src/dte/authorizer.zig`, caught by "authorizer: a handler's SQL runs no PRAGMA, one that reads or one read as a table"
  - break: in `src/dte/authorizer.zig`, caught by "authorizer: a handler's SQL makes, changes and drops no table"
- **held.** SQL that reads or writes the framework's own tables is refused, through a view or a trigger too.
  - the mistake: "authorizer: a project's SQL cannot reach the framework's table, nor its file" in `src/dte/storage.zig`
  - the mistake: "authorizer: a view or a trigger of the project's that reaches the table is refused" in `src/dte/storage.zig`
  - the mistake: "SQL that names the framework's table is refused as SQL that cannot be run; the row stays" in `src/sim_sidecar_sql_values.zig`
  - correct code: "query_raw: single row round trip" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "authorizer: a project's SQL cannot reach the framework's table, nor its file"

### 26. Every statement fits the tables, and is given all its values, before the server runs: in part

- **held.** The build refuses SQL that names a table or column that is not there, or gives a statement too few or too many values.
  - the mistake: "queries: each statement SQLite cannot prepare, and what is said of it" in `src/annotation_queries_test.zig`
  - correct code: "queries: SQL the server runs is not refused" in `src/annotation_queries_test.zig`
  - break: in `src/annotation_queries.zig`, caught by "queries: each statement SQLite cannot prepare, and what is said of it"
- **held.** The server refuses the wrong number of values too, for what the build cannot count.
  - the mistake: "guarantees: a statement given too few or too many values is refused by the server" in `src/database_guarantees_test.zig`
  - correct code: "execute_raw: insert and verify" in `src/dte/storage.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a statement given too few or too many values is refused by the server"
- **in part.** The build and the server refuse the same statements.
  - the mistake: "queries: the server's refusals are the build's" in `src/annotation_queries.zig`
  - correct code: "queries: SQL the server runs is not refused" in `src/annotation_queries_test.zig`
- **open.** That holds for SQL that a Zig handler keeps in a constant or in a function, and for a list of values with a spread in it.
  - as it is today: "queries: SQL the server runs is not refused" in `src/annotation_queries_test.zig`

### 27. The migrations make exactly what `schema.sql` makes: held

- **held.** The build refuses migrations whose tables, columns, indexes or rows differ from those of `schema.sql`.
  - the mistake: "a project's tables: what the build refuses, and what it does not" in `src/annotation_migrations_test.zig`
  - the mistake: "a project's tables: what differs is shown, from both sides, and bounded" in `src/annotation_migrations_test.zig`
  - correct code: "a project's tables: both shops of this repository agree with their migrations" in `src/annotation_migrations_test.zig`
  - break: in `src/annotation_migrations.zig`, caught by "a project's tables: what the build refuses, and what it does not"
- **held.** The same for a view and a trigger.
  - the mistake: "a project's tables: a view or a trigger that differs is refused, at its difference" in `src/annotation_migrations_test.zig`
  - correct code: "a project's tables: a view and a trigger that agree are taken" in `src/annotation_migrations_test.zig`
  - break: in `src/annotation_migrations.zig`, caught by "a project's tables: a view or a trigger that differs is refused, at its difference"

### 28. An error of the build names your line and shows your tables: held

- **held.** SQL that is wrong is shown at its place in your file, with the columns or tables there are and the nearest name.
  - the mistake: "queries: each statement SQLite cannot prepare, and what is said of it" in `src/annotation_queries_test.zig`
  - the mistake: "queries: the words of the guide are the build's" in `src/annotation_queries_test.zig`
  - correct code: "queries: SQL the server runs is not refused" in `src/annotation_queries_test.zig`
  - break: in `src/annotation_queries.zig`, caught by "queries: each statement SQLite cannot prepare, and what is said of it"

### 29. A migration happens whole, with its record, or not at all: in part

- **held.** A migration that fails leaves the tables and rows as they were.
  - the mistake: "migrations: refused, a migration the rows do not allow, rolled back whole" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, schema.sql that fails on a new database, which stays new" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, a migration whose failed statement ended the transaction itself" in `src/dte/migrations_test.zig`
  - correct code: "migrations: a database that is behind gets what is missing, one after the other" in `src/dte/migrations_test.zig`
  - break: in `src/dte/migrations.zig`, caught by "migrations: refused, a migration the rows do not allow, rolled back whole"
- **held.** So does one that the database refuses to finish.
  - the mistake: "guarantees: a migration whose COMMIT returns an error is refused, and nothing of it is kept" in `src/database_guarantees_test.zig`
  - correct code: "migrations: a database that is behind gets what is missing, one after the other" in `src/dte/migrations_test.zig`
  - break: in `src/dte/migrations.zig`, caught by "guarantees: a migration whose COMMIT returns an error is refused, and nothing of it is kept"
- **in part.** A server killed in the middle of one leaves it to the next start, which makes it whole.
  - the mistake: "scaffolded project: a server killed in a migration leaves it to the next, whole" in `src/project_tests_migrations.zig`
  - correct code: "migrations: a database that is behind gets what is missing, one after the other" in `src/dte/migrations_test.zig`
- **in part.** A start that ends because your handlers do not load has applied none: the version before it starts on the database as it is.
  - the mistake: "scaffolded project: a new version whose handlers do not load applies no migration" in `src/project_tests_migrations.zig`
  - correct code: "migrations: a database that is behind gets what is missing, one after the other" in `src/dte/migrations_test.zig`
- **open.** A power cut in the middle of one leaves the old tables or the new ones.

### 30. A start refuses a database that is newer, changed by hand, or not ours: held

- **held.** A database that a newer server migrated, one whose migrations are others, one whose tables were changed by hand and one with no record are refused, and stay as they are.
  - the mistake: "migrations: refused, a database newer than the server" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, a migration changed after it was applied" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, tables without a record" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, a record that is not what the server writes" in `src/dte/migrations_test.zig`
  - the mistake: "migrations: refused, tables that something else changed" in `src/dte/migrations_test.zig`
  - correct code: "migrations: a database that is behind gets what is missing, one after the other" in `src/dte/migrations_test.zig`
  - break: in `src/dte/migrations.zig`, caught by "migrations: refused, a migration changed after it was applied"
  - break: in `src/dte/migrations.zig`, caught by "migrations: refused, tables that something else changed"

### 31. A start never makes a database by itself: open

- **open.** A server started on a path with no database is refused, unless it was told to make one.
  - as it is today: "migrations: a new database is made from schema.sql, with every migration recorded" in `src/dte/migrations_test.zig`

### 32. `backup` and `restore`: one moment, checked, never over a live database: open

- **open.** A command takes a backup of one moment and checks it, and another puts it back.

### 33. For each statement, the tables it reads and writes are known: in part

- **held.** Every table a statement reads or writes counts, through a view, a trigger and a reference that cascades, so a live page is made again when what it showed was saved.
  - the mistake: "tables: a join reads both tables; a read of no column reads its table" in `src/dte/storage.zig`
  - the mistake: "tables: a view reads the tables beneath it" in `src/dte/storage.zig`
  - the mistake: "tables: a trigger's writes are its statement's" in `src/dte/storage.zig`
  - the mistake: "tables: ON DELETE CASCADE writes the child table" in `src/dte/storage.zig`
  - the mistake: "statement cache: the tables are kept with the statement" in `src/dte/statement_cache_test.zig`
  - the mistake: "tables: a statement SQLite prepares again after a schema change is captured again" in `src/dte/storage.zig`
  - the mistake: "guarantees: a key that is changed or taken away writes the tables that name it" in `src/database_guarantees_test.zig`
  - correct code: "streams: a write to a table its page read sends it again, one to another table does not" in `src/sim_sidecar_streams.zig`
  - break: in `src/dte/storage.zig`, caught by "tables: ON DELETE CASCADE writes the child table"
- **open.** Also SQLite's own table of counters, `sqlite_sequence`.
  - as it is today: "guarantees: a counter SQLite keeps moves with no write of its table" in `src/database_guarantees_test.zig`

### 34. `check` runs your tests in seconds, each on a database of its own: in part

- **in part.** Each test starts with new tables, so what one saved is not seen by the next, and two runs say the same.
  - the mistake: "scaffolded project: check runs its handlers in the simulated server, twice the same" in `src/project_tests_check.zig`
  - correct code: "check: a test of what the project has is let through" in `src/check_before.zig`
- **open.** They take seconds.

### 35. Every failure above can be made to happen in a test: in part

- **held.** In the framework's own tests a save that cannot be finished, a full disk and a kill are made to happen.
  - the mistake: "guarantees: a request whose COMMIT returns an error is not answered, and the server stops" in `src/sim_sidecar_guarantees.zig`
  - the mistake: "migrations: refused, a full disk, which says how much room a rebuild needs" in `src/dte/migrations_test.zig`
  - the mistake: "saves: a server killed right after its answers has every save it answered" in `src/integration_tests_saves.zig`
  - correct code: "guarantees: a request whose COMMIT succeeds is answered" in `src/sim_sidecar_guarantees.zig`
  - break: in `src/dte/storage.zig`, caught by "guarantees: a request whose COMMIT returns an error is not answered, and the server stops"
- **open.** In the tests of your application, `check`, you can make them happen too.
