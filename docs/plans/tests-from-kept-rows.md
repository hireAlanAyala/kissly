# Design: a test that begins with rows from before a rule changed

2026-12-28. Accepted by the owner with the test format
(`../internal/decision-test-format.md`). Nothing is built.

## Recommended

1. **Old rows: build one thing.** A test may begin from *kept rows*: plain
   `INSERT`s, as the tables were after a named migration. `check` plays the
   migrations up to it, puts the rows in, plays the later ones, then the
   steps. `check --keep` writes the file, from a test on that day's code.
2. **A driver in ordinary code: do not build it.** The ways out exist.
3. **The renamed field: do nothing new.** Two sentences in the guide.

## What a developer types

**The old booking** (the recipe "Keep old promises"). In January, or later
in a checkout of January's commit, with a test that books and stops there:

```
kissly check --keep=tests/kept/0001_january.sql tests/ann_books.test
```

It writes `INSERT INTO bookings (rowid, id, starts_at, paid_cents,
refund_cents) VALUES (1, '5f0c…e1', 1772323200000, 8000, NULL);`. `0001` is
the migration the rows are of. `tests/old_terms.test`, today:

```test
test: a booking made in January keeps January's terms

from kept/0001_january.sql
at 2026-02-28 12:00
ann GET /bookings/$early
    -> show_booking ok
    shows "in the last 24 hours and you get $40.00 back"
ann POST /bookings/$early/cancel
    -> cancel_booking ok
    shows "You get $40.00 back."
expect SELECT terms, refund_cents FROM bookings WHERE id = $early
    -> 1, 4000
```

`$early` is the id it was in January: an id is its name's (`id_of`). Migration
0002 runs on Ann's row at each start: its `DEFAULT 1` is tested, as never before.

**The four refused cards.** No table changed: the rows are of the newest
migration. Before the limit moves, `five_refused.test` cut after its fourth
refusal is kept, `--keep=tests/kept/0004_four_refused.sql`. Then:

```test
test: four refusals from before the limit was three are the end

from kept/0004_four_refused.sql
at 2026-01-05 10:05
ann plays sign_in {"email": "ann@example.com"}
ann GET /bookings/$a
    -> show_booking ok
    shows "Your cards were refused 4 times."
ann POST /bookings/$a/pay {"card": "card-ok"}
    -> pay_again too_many_tries
```

Ann signs in by her mail and is the kept user: a cookie is not a row.

- `from` is the line after `test:`, once, and no step. The next line is an
  `at`: the rows hold times, and no start time is assumed.
- The file holds `INSERT`s of literal values only; SQLite's authorizer
  refuses the rest. The schema is not in it: the migrations are. That day's
  constraints hold: a row January's `CHECK` refuses stops the test.
- `--keep` takes one test, refuses while a worker still runs, and refuses a
  number that is not the newest migration. Rows keep their `rowid`.
- `audit.txt` says `reached from kept rows by old_terms.test`. When
  production has no old row left, branch, test and file go together.

## The ways that were weighed

| Way | False confidence | Determinism | Requests `check` makes up | The schema changes again |
|---|---|---|---|---|
| **Kept rows at a migration, written by `--keep`** (recommended) | Low: actions of that day made them. A file edited by hand can say what never was; the day's constraints catch part, a reviewer reads the rest | Same file, same database | Later, some runs begin from each file: an `assert` old rows break is found | Later migrations play on it at every start, as on production. One that fails on old rows fails the test: a true finding |
| Migrations from an earlier schema, rows written by hand | Middle: rows are held to the old schema, but no action made them | Same | Same | Same. But a rule changed in code only has no migration to stand at |
| A kept database file | Low when a test made it. Not readable in review: 188 KB for the booking app, 12 KB for the recipe; text is under 1 KB | Same | Same | Same |
| A kept request replayed | None, and little tested: `replay kept/` gives handlers the rows of the text; no query runs, no migration | Same | None | The text is of one call; a new column breaks it |
| Ordinary code that prepares rows | High: today's schema, today's idea of an old row. It writes `terms = 1`, which is what the migration was to prove | The code's own | None: `check` cannot read code | Edited by hand each time |
| Plain SQL on today's schema | High, the same | Same | Could begin from it | Edited by hand each time |
| Nothing new | A function test passes while the query, the handler or the migration is wrong: river 02 gave old bookings new terms and 134 tests passed | | | |

By `decision-new-primitives.md`: what exists does it much worse (243 lines
of Zig for us), and the mistake came in two of two rule changes, once in money.

## What it cannot do

- Begin with a worker running: workers are not rows yet (`gaps/lost-worker`).
  Or as a visitor of before: only a person who signs in is found again.
- Stop a file written by hand (the way out when the old code is gone;
  review is its only guard), or an `at` before the rows' own times.
  Or begin from production's rows: a backup under `dev` does that, by hand.
- Promise that a list still works: `sign_in.steps` reads one code with a
  `let`, and a kept code of the same mail would be a second row.

## 2. A driver in ordinary code: not built

It would need a call for each step (request, clock, worker's end, late
cron, rows) in each language, kept the same as `.test` for ever: the second
framework. And `check` could not read what it played: no `audit.txt` line,
no learned input, no shortened failure, no found test.

The ways out that exist, which the guide should name in one place:

- **A calculation, over thousands of values:** the language's own test tool
  on the function. The agent's loop over amounts was the right test; a
  `.test` holds the way through the page at two or three edges. A test is
  at most 1,000 steps (`steps_max`), so a walk of thousands is not one.
- **Rows of the past:** kept rows. Any language can write the file.
- **The real server:** `dev`, HTTP and SQLite from any language, real time.

If asked again: steps as text down a pipe, a JSON line back each. It waits.

## 3. The renamed field: the price, and one habit

Measured on river 03: 407 lines in 124 files, 353 of them one request, the
booking, in two forms; the price per hour became the total, so each needed
arithmetic. It began 124 tests and few were about it. A list is for that,
and the application had one, for signing in. Smallest thing: the guide's
"Steps that many tests begin with", and `level-growing.md`, say that the request
most tests begin with is the next list; a test about the price writes it out.

## Rejected, beside the table's rows

- **A step that writes a row**: ruled out already, and the "ordinary code"
  row at any point of a test. **The old code built and played by `check`**:
  a second version of handlers, SDK and maybe `kissly` in one run.
- **A kept log replayed** (the rows, larger); **the schema in the file** (two
  sources); **a note for a request that opens many tests** (convenience).

## Order and size

| | What | Rough size |
|---|---|---|
| 1 | `from`: parser, printer, round-trip fuzzer, refusals before a run (no file, a number past the newest, no `at`), loader (migrate to N, authorizer, inserts, migrate on), what a failure says | 900 lines of Zig with tests |
| 2 | `check --keep`: the writer, its refusals | 350 |
| 3 | `audit.txt`'s `from kept rows`; the guide (with the ways out in one place, and the next list); the recipe's `old_terms.test`; a case in `gaps/` from river 02 | 350 |
| 4 | Random runs that begin from kept rows, said in the summary line | 250, after 1 to 3 are used once |

Built: 1, 2 and 3 (`src/check_kept.zig`, `migrate_kept` in
`dte/migrations.zig`, `docs/guide/testing-kept-rows.md`,
`gaps/old-rows`), and the recipe "Keep old promises"
(`site/docs/recipes/keep-old-promises.md`), whose app has an
`old_terms.test` of its own that begins from January's booking. Left: 4.

## The words it adds

1. `from kept/0001_january.sql` as a line of a `.test`, under `test:`. It
   is no step, but it stands at the edge of "a test never writes to the
   database". Other words: `begins from`, `on`.
2. `tests/kept/NNNN_name.sql`, the migration in the name; `--keep=<file>`;
   an `at` required after `from`; `reached from kept rows by` in `audit.txt`.
3. No driver in ordinary code, and nothing new for the renamed field.
