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
| The loop's wait (`Server.wait_begin`) | A server with nothing to do keeps nobody's checkpoint back |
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
- All the queries of one handler see one state, which they did not
  before (promise 8 of `database-guarantees.md`).

## The -wal

SQLite moves the -wal into the database at a commit, and begins it again
at the next write when no reader is in it. Both happen with nothing
held, as before. Another program's checkpoint waits for a held state for
at most a tick.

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
  statement starts: none that writes starts while held. It finds a write
  whose function forgot the release, in every simulation and fuzzer.
- `src/dte/storage_reads_hold_test.zig`; the mutation turn and the
  loop's wait in `src/sim_sidecar_concurrency.zig`. The simulation's
  loop tells the server of its wait as `main.zig`'s does
  (`TestHarness.tick_server`).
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
  database, a read waits twice.
