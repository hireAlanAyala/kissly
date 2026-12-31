# Decision: the reads of a tick are held at one state of the database

## What goes wrong without it

A query by itself begins and ends a read transaction. In SQLite that is
its lock on the database's files, taken and let go: two `fcntl` and an
`fstat` for each query. Under load it was about two fifths of the server
thread's time for a page (2026-12-30, both shops).

Measured on the example, 20,000 pages (2026-12-30): the server made
40,282 `fcntl` calls without the hold and 402 with it.

## The rule

The storage keeps one statement of its own stopped at its row
(`Storage.reads_hold`, `PRAGMA user_version`: one row whatever the
database holds). While it is, SQLite keeps the connection's read
transaction open, and the queries after it take no lock. The connection
stays outside any transaction as the rest of the code means it
(`in_transaction`), which is why it is a statement and not a `BEGIN`.

**It begins** at a query of a handler's or a worker's outside a
transaction. A transaction's reads are its own.

**It ends**, in `reads_release`, before anything that must not rest on an
older state or that an open read keeps back:

| Who | Why |
|---|---|
| `begin`, and each write outside a transaction (`execute`, `execute_raw`, a script, the packs' own, the log's row) | A write begun at an older state is refused by SQLite when another program saved since |
| The mutation turn (`Mutations.turn_take`) | A save rests on its rows: they are read at a state taken with the turn |
| The tick (`changes_check`) | `PRAGMA data_version` is the held state's, so another program's save would never be seen, and no live page sent |
| `write_lock_free` | It would be told of the old state, not of the lock |
| The packs' checkpoint (`storage_packs.sync`) | This connection would be the reader that keeps it from finishing |
| The loop's wait (`Server.wait_next`, when it says to wait) | A server with nothing to do keeps nobody's checkpoint back |
| The rescue of a lost database | What is written out is the newest |

**Its bound** is one tick (10 ms) and the work of one pass of the loop.
It is never held across a wait, a transaction or a commit.

## What a read sees

- Every save of this server: each begins after a release, so every state
  held is taken after the last commit. A live page drawn after a commit
  has it.
- Not what another program saved since the hold began, for at most a
  tick. The tick sees that save (`changes_check`) and the pages drawn
  after it have it.
- A save's rows are of a state taken with its turn or after it, each
  time the turn is given (`slot_reads_begin` asserts it).
- All the queries of one handler see one state, which they did not
  before (promise 8 of `database-guarantees.md`).

## The -wal

SQLite moves the -wal into the database at a commit, and begins it again
at the next write when no reader is in it. For the server's own saves
both happen with nothing held, as before: its -wal does not grow under
pages and saves without pause (tested). For another program's they do
not, and two things are worse than before.

**A checkpoint by another program that does not wait mostly fails on a
busy server.** `PRAGMA wal_checkpoint(TRUNCATE)` from the `sqlite3`
tool, which waits for nothing unless told to, beside page load
(2026-12-31, three runs each, a noisy machine):

| | Not done, without the hold | Not done, with it |
|---|---|---|
| No timeout | 0 of 21, 1 of 57, 1 of 69 | 62 of 64, 50 of 57, 100 of 101 |
| A timeout of 5 s | 0 of 472 | 0 of 104 |

It answers `1|...` and harms nothing. A program that waits is kept back
for at most a tick, so the rule for one that checkpoints beside a
running server is a timeout: `.timeout 5000` in the tool,
`sqlite3_busy_timeout` in a program. The guide says so
(`build-dev-deploy.md`, beside SQLite's own copy).

**The -wal grows further beside another program that writes without
pause.** SQLite moves the -wal at that program's commit only when no
reader is at an older state, and on a busy server one now nearly always
is. Pages without pause from 50 callers, the other program committing
one row of 3 kB at a time, the -wal's largest size from an empty one
(2026-12-31, each number a run, a noisy machine):

| The other program | Without the hold | With it |
|---|---|---|
| About 400 saves a second, 15 to 25 s | 4.2, 4.2, 4.3, 4.3 MB | 4.4, 5.6, 6.6, 9.2, 17.3 MB |
| About 2,000 a second, 15 s | 4.2, 4.3, 4.3 MB | 5.1, 12.8, 27.2 MB |
| About 2,000 a second, 60 to 80 s | 4.2, 98.8 MB | 10.2, 58.4 MB |
| As fast as it can | 225 MB, 5.7 GB | 573 MB, 2.1 GB |

The ordinary case is worse; the case with no bound was there before. It
takes another program that never rests, and the server's own saves do
not cause it. Accepted for the locks saved on every page: the server is
the database's writer, and another program beside it is a tool used for
a moment. Not done: a tick that holds nothing now and then, so that
such a program's checkpoint gets through.

## Failures

- **The hold is not taken** (a lock on the whole database, a fault of
  the disk): the queries read one by one, as they did, and the one that
  follows meets the fault and says it. Nothing is logged for the hold.
- **A query fails while held**: the hold stays, to the tick. SQLite keeps
  a reading statement through another's failure.
- **A statement left at a row** would keep a read transaction past the
  release: `reads_release` asserts that none is left, at every tick and
  every `begin`.

## Who checks

- `reads_release` asserts the flag against the statement, and that no
  read transaction is left.
- Under `constants.verify`, SQLite calls `reads_held_check` as each
  statement starts: none that writes starts while held. This is the one
  check at the place where every write begins. It finds a write whose
  function forgot the release **only when a read is held as that write
  starts**, and says nothing otherwise. A test's own pages left one held
  at few such places: an attack planted three faults that every test
  passed (2026-12-31).
- So the simulations and three fuzzers (`sidecar_answer`,
  `mutation_turn`, `streams`; `packs` through the harness) run with a
  read held from each tick's check on
  (`Storage.test_reads_held_after_check`), as a page read just after it
  leaves them on a busy server. Every write, and every turn taken, that
  a simulation or one of these fuzzers reaches then meets a held read.
  What no test reaches is still not found.
- `slot_reads_begin` and the native prefetch assert that a slot with the
  turn reads with nothing held: pair of `Mutations.turn_take`, which
  lets go each time it gives the turn, also to a slot that had it (a
  save rerouted from one trip to two).
- `Server.wait_next` lets go itself when it says to wait, so the loop
  cannot wait without it; the simulation's loop asks as `main.zig`'s
  does and asserts nothing is held (`TestHarness.wait_ask`).
- The three faults, planted again, each fail for its reason: `holds_end`
  without its release (`reads_held_check`, in the simulations),
  `turn_take` that lets go only for a new turn (`slot_reads_begin`, in
  the simulations and `mutation_turn`), `wait_next` without its release
  (`wait_ask`).
- `src/dte/storage_reads_hold_test.zig` (each function that lets go, by
  name: `Ender`); the mutation turn and the loop's wait in
  `src/sim_sidecar_concurrency.zig`.
- `streams_fuzz.zig` writes from another connection beside live pages,
  and `mutation_turn_fuzz.zig` holds reads beside saves: both run with
  the check above.

A test or a fuzzer that reads through the server's connection itself is
a page of the tick: it sees the state held. To see what another
connection just wrote it lets go first (`reads_release`).

## Not done

- **`locking_mode=EXCLUSIVE`, or the `unix-excl` VFS**: no locks at all,
  and no other program could read the database: `kissly backup` beside a
  running server, the `sqlite3` tool.
- **A `BEGIN` around the reads**: every `in_transaction` in the code
  would have to ask which kind.
- **A hold for each request**: most pages are one query, and gain
  nothing.
- **A wait of its own for the hold**: it waits as a query does
  (`busy_timeout_ms`). Where another program has locked the whole
  database, the hold waits and then the query: not seen when tried (all
  readers locked out for 8 s, with and without the hold a page answered
  at 8.1 s), since the lock is gone when the hold has it.
