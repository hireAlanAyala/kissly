# A session that begins from a copy of the development database

Paused with the rest of `repl` (`../internal/decision-repl-paused.md`).

2026-12-29. Example shop, `dev` running, main at `b0deffc5`.

## Verdict: (b), possible with named refusals

With 60 lines of hack the player begins from a copy, and the same action gives the same answer. Four things go wrong **silently** unless handled: running workers, the start time, revoked people, a site's database. About 900 lines with tests.

**`from kept/...` does not do most of it.** It needs a new database and takes only INSERTs, at most 1 MiB. The simulated server's normal start does it: it opens the file already in its place, checks and migrates it.

## Answers

**1. Same result: yes.** Read: `GET /orders/<id>` had the same rows and answer. Write: a stock transfer, sent as a page sends it, had the same rows read, status, writes and answer, and the SQL dumps of both databases afterwards were identical. The real files kept their SHA-256.

**2. Log and marker.**
- *Database only:* the player makes a new log and numbers on after the marker. The server's warning that worker work is missing is below the level `check` shows (read in the code). So ignoring the log hides a fault: running workers vanish.
- *Both:* they fit; nothing to reset. Copy the database first, then the log.
- *A race:* a worker that ended between the two copies had its end applied before step 1. Copy again if the log grew meanwhile.

**3. A worker running at the copy**, three ways:

| Way | The session sees |
|---|---|
| No log | row says `processing`; its end is refused: "it does not run for this id" |
| Log, as a restart | its failure action ran before step 1: `failed` |
| Log, kept running (7 lines) | its end can be typed, `given` is checked, it times out |

Take the third. Its timeout counts from the session's start: say so.

**4. The clock.** Begin at the real time. Each cron first runs one interval later: `purge_login_codes` at exactly 60 s, deleting the real expired code. (`dev` runs all as it starts.) From 2026-01-01, real codes never expired and nothing said so; with the log, it stopped with an unnamed `NeverSettled`. Refuse a start before the last save.

**5. A person: yes, with nothing from their cookie.** I signed a new one with the test key, for an id read from the rows:

    let ann = SELECT user_id FROM users WHERE email = 'ann@example.com'
    ann GET /orders/$hers

A browser not signed in works the same from its `visitor` id; others were refused. The words are accepted (the owner, 2026-12-29): the `let` and the step above, with nothing new in the language. How a browser that is not signed in is named, by its `visitor` id, is still open. A signed-in person gets a new visitor id, so rows tied only to their browser are not found.
**Trap:** after "sign out everywhere", a session starting in that second answered `not_found`. Stamp the cookie after the cutoff.

**6. Uploaded files** (`examples/files`; the shop has none). Actions use only names: showing and deleting worked, 48 hours later too, and the real folder kept its files. Only a worker reads the bytes, and none runs. The copy holds the key that opens these files.

**7. Wrong databases.**

| Database | Result |
|---|---|
| Pending migration | applied to the copy, played |
| Pending migration that fails on a row | refused, line and cause named |
| Newer, edited migration, tables changed by hand, another project's, not Kissly's | refused, well worded |
| **A site's, half reset, no mark, empty** | **accepted silently** |

The last row needs new refusals. The others advise `restore` or `reset`: wrong here.

**8. 201 MB**, on a busy machine. First copy with `backup`: 2.1 s. Each replay: file copy 0.05 s, open 2.6 to 3.8 s (small database: 0.2 s). One `fsync` took 2.5 of 2.6 s; a thrown-away copy needs none (not tried without).

## What a session must say at its start

1. Which database, when copied, its size; the real one is not touched.
2. The time, standing still.
3. Migrations applied to the copy only.
4. Each running worker: name, id, data; its timeout counts from now.
5. Crons first run one interval from now, on these rows.
6. No one is signed in; how to be someone.
7. Files: names only.
8. Mails, codes and keys are real.
9. It cannot be saved as a test: no test has these rows.

**Refuse:** not marked `development`; half reset; empty; log missing or not its own; log still growing; start before the last save; too large; and all a server's start refuses.

## Expected lines

Copy with log 100, refusals 180, workers 60, people 120, start text 90, tests 350. A session must also skip `audit.txt`: `check` replays the log from an empty database for it.

## Not tested

A large log (mine was 7 KB, read at every start); several or waiting workers; a database of a really older Kissly (I only removed the mark); saves during the copy; pages with their script; `back` and edits; Zig handlers.

## Faults in Kissly itself

None seen in what ships. Only through my hack: when a run cannot open its database, `check` prints a memory leak after its error.
