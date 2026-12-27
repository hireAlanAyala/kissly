# What a database's adapter must guarantee

Begun 2026-12-27, asked for by the owner. An inventory, not yet the
contract: the contract is written before a second database is, and nothing
is built for one now (`decision-build-rules.md`, "What may change under
us"). Add to it whenever a rule is found to rest on SQLite.

## Ruled

- **Every guarantee, or the adapter is refused.** No weaker mode, and no
  list of exceptions (2026-12-25).
- **This server is the only writer**, whichever database it is. Others may
  read (owner, 2026-12-27).
- **The SQL is the application's.** Another database may mean writing some
  of it again. The framework translates none.
- **Speed may be traded; a guarantee may not.** Whoever chooses a database
  over a network is told what it costs in speed, and it is their choice
  (owner, 2026-12-27). The adapter's page says it in numbers.
- **It is SQL** (2026-12-25).

"Held" is held today with SQLite. "Decided" is ruled and not built.
"Open" is held by nobody.

## 1. Saves

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 1 | One server for one database, by any name | Held by the log's lock; decided: on the database's file | A lock over a network can be lost while its holder goes on. Each save must prove that it still holds it |
| 2 | No other program writes | **Open.** A second server is refused; the `sqlite3` tool is not | Permissions: only the server's login may write |
| 3 | A handler's writes are saved together or not at all, with the framework's own rows (a worker asked for, a session revoked, the bound of time) | Held; the workers' rows are decided | One transaction in one database |
| 4 | "Saved" is said only when it is, and "nothing was changed" only when nothing was | Held. A COMMIT that fails stops the server | A connection lost during COMMIT leaves it unknown. The adapter must be able to ask afterwards |
| 5 | What was saved is there after the server is killed; what a power cut may take is stated | Held: the last seconds | The database's settings, set and read back, never assumed |
| 6 | Saves commit in the order of their times, one at a time | Held by the server, not by SQLite | Nothing |
| 7 | A failure is given its true cause: full, not reachable, not writable, damaged, or the application's rule | Decided (`../plans/keep-the-data.md`) | Not reachable is a cause that SQLite does not have |

## 2. Reads

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 8 | All the rows given to one handler are of one moment | Held: the server reads them without a save between | Many databases give each statement a moment of its own unless told otherwise |
| 9 | What a mutation read is still true when it saves | Held by the mutation turn | Rests on 2 |
| 10 | A prefetch and a worker cannot write | Held: a statement that is not read-only is refused | A function called in a SELECT may write |
| 11 | A list has a limit, a fixed number in the SQL | Decided: the build refuses one without | Its spelling is the adapter's: `LIMIT 50`, `FETCH FIRST 50 ROWS ONLY`, `TOP 50` |
| 12 | `db.query` that finds a second row fails | Held | Nothing |
| 13 | One statement cannot hold up the server without bound | **Open** in the server, where a slow query stops everyone. `check` stops one | Most have a time limit for a statement |

## 3. The same input, the same output

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 14 | A handler's SQL reads no clock and draws no randomness, in a view, trigger or default either | Held: `framework/authorizer.zig` | Some databases label the functions whose answers vary |
| 15 | Nor the machine's time zone or language | Open in part: `'localtime'` | Zone and language are settings of the connection |
| 16 | The same rows sort and compare the same on every machine | Held: text by its bytes | Text is often sorted by a language's rules, which change with a version |
| 17 | Rows without ORDER BY come in no promised order | **Open**: nothing says so to a developer | It shows sooner elsewhere |

## 4. Values

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 18 | What was written is what is read: whole numbers of 64 bits, text, bytes, null | Held | Some refuse a zero byte in text; there are many more types (decimal, boolean, time), each needing one answer |
| 19 | A number the language cannot hold is refused, never rounded | Held by the SDK | The same for decimals |
| 20 | A value is always a parameter and never pasted into SQL | Held: the SQL is a literal | How a parameter is written (`?1`, `$1`) |
| 21 | The limits: the SQL of a statement, a value, a row, the rows of an answer | Held (`../guide/reference-limits.md`) | They are the framework's and stay the same |

## 5. Writes

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 22 | `.expectRows(n)` counts the rows the statement matched | Held | MySQL counts by default only those whose value changed |
| 23 | A write that replaces a row in silence is refused | Held (`REPLACE`) | Each dialect has its own |
| 24 | `UNIQUE`, `CHECK`, `NOT NULL` and `REFERENCES` are enforced, and the one broken is named | Held; foreign keys are off in SQLite until asked for | Checked at each statement and not put off to COMMIT |
| 25 | A handler cannot end the transaction, change a table or a setting, or touch the framework's tables | Held | Permissions, and the build |

## 6. The build

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 26 | Every statement is good on the tables as they will be, and is given all its values | Held: SQLite prepares it on tables in memory | A real one of that version at build time, on any machine and offline |
| 27 | Migrations make exactly what `schema.sql` makes | Held | The tables read back and compared |
| 28 | An error names the developer's line and shows the tables | Held | The adapter's own words, in the framework's form |

## 7. The tables

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 29 | A migration happens whole, with its record, or not at all | Held | **MySQL commits at each change of a table, so it cannot give this as we do** |
| 30 | A start refuses a database that is newer, changed by hand, or not ours | Held | Read from the database's own catalogue |
| 31 | A start never makes a database by itself | Decided | The same |
| 32 | `backup` and `restore`: one moment, checked, never over a live one | Decided | May be the database's own means, behind the same two commands |

## 8. Live pages and tests

| # | Guarantee | SQLite, today | Take care elsewhere |
|---|---|---|---|
| 33 | For each statement, the tables it reads and writes, through views and triggers too. More may be said, never less | Held: SQLite's authorizer tells | The hardest to have elsewhere. "Every table" is a true answer and a slow one |
| 34 | `check` runs an application's tests in seconds, each on a database of its own | Held: in memory | A server to start, and tables to make anew for each test |
| 35 | Every failure above can be made to happen in a test | Held for SQLite's | A lost connection at every step |

## What this shows already

1. **PostgreSQL can probably give all of these. MySQL probably cannot**:
   29 fails as it stands. That is from their documents as remembered, and
   nothing was tried.
2. **Three are open with SQLite itself**: another program's write (2), a
   query that never ends (13), and the order of rows without ORDER BY
   (17). They are worth closing for their own sake.
3. **What is hardest elsewhere is not the SQL**: a COMMIT whose answer was
   lost (4), a lock that was lost (1), the tables a statement reads (33),
   and a fast `check` (34).

## Accepting an adapter

As for a language's: each guarantee has a mistake planted for it, and
correct code beside it that must pass. An adapter is accepted when it
refuses every mistake and passes all the correct code. SQLite's must pass
the same.
