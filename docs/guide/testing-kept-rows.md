# Test a rule that changed, on rows from before

A test begins with an empty database, so every row in it was written by
today's code. When a rule changes for new rows only, the rows that matter
are the ones no test makes: the booking sold in January, on January's
terms. A test can begin from such rows, kept in a file.

## Keep the rows before the change

Before you change the rule, name a test that makes the rows and stops:

```
tiger-web check --keep=tests/kept/0001_january.sql tests/ann_books.test
```

When the test passes, `check` writes what it left, a row a line:

```sql
INSERT INTO bookings (rowid, id, starts_at, paid_cents, refund_cents) VALUES (1, '70d14f2d84f6b984314013d3a00d04eb', 1772791200000, 8000, NULL);
```

`0001` is the number of your newest migration: the rows are as it left
the tables. Commit the file. Is the change made already? Run the command
in a checkout of the commit before it, or write the `INSERT`s by hand. A
file written by hand can hold what never was, and only its reader guards
that.

`--keep` takes one test and writes a file once. It refuses a file that
is there, a number that is not the newest migration's, a test that left
no row, and a test at whose end a worker still runs: a worker is no row.

## Begin a test from them

Then the rule changes. Here a migration gives each booking its terms:

```sql
ALTER TABLE bookings ADD COLUMN terms INTEGER NOT NULL DEFAULT 1 CHECK (terms IN (1, 2));
```

`tests/old_terms.test`:

```test
test: a booking made in January keeps January's terms

from kept/0001_january.sql
at 2026-02-28 12:00
ann POST /bookings/$early/cancel
    -> cancel ok_all_back
    shows "You get all of it back."
expect SELECT terms, refund_cents FROM bookings WHERE id = $early
    -> 1, 8000
```

- `from` is the line under the test's name, once. It is no step.
- The next line is an `at`. The rows hold times of their own, so the test
  says when it begins.
- `$early` is the id it was in January: a name's id is the same in every
  test. It has its value from the first request that sends it.
- A person who signs in with her mail is the person of the kept rows. A
  cookie is no row: a visitor of before cannot come back.

`check` makes the tables as migration `0001` left them, puts the rows in,
and runs every later migration on them, as your server does on your real
database. So the migration is tested too. One that sets every old booking
to the new terms fails this test, and no test that begins from nothing
can notice it. One that does not run on the rows fails the test at its
`from` line, in SQLite's words: a server with such rows would not start.

## What the file holds

`INSERT`s of written values into your own tables, and comments. A line
that is anything else is refused with its place, and no test that begins
from the file runs: another statement, a `SELECT`, a function, a
parameter, or a column left out whose default is the clock or a random
number. The same file gives the same rows on every run.

- The constraints of that day hold. A row that January's `CHECK` refuses
  was never there, and stops the test.
- A trigger does not run as the rows go in: what it wrote is in the file.
  Foreign keys are checked when all the rows are in.
- Sessions, uploaded files and workers are not rows of yours, and are not
  kept.
- A file is at most 1,048,576 bytes.

Each refusal, with the line to write: [what `check` refuses](testing-errors.md).

## In `audit.txt`

A rule that only such tests reach says `reached from kept rows by
old_terms.test`. It is a branch for rows of before. When your real
database has no such row left, the branch, the test and the file go
together.

## What it cannot do

- Begin with a worker running, or as a visitor of before.
- Know that an `at` is later than the times in the rows.
- Begin from your real rows. For those, restore a backup and run
  `tiger-web dev` on it.
- Give the requests `check` makes up an old row: they begin from nothing.
- Promise that a list of steps still works. One that reads a single row
  with `let` may now find two.

## When a `.test` is not the tool

| You want to try | Use |
|---|---|
| A calculation, over thousands of values | Your language's own test tool, on the function. A `.test` holds the way through the page at two or three edges: a test is at most 1,000 steps |
| Rows of the past | Kept rows, above. A program in any language can write the file |
| The real server, in real time | `tiger-web dev`, over HTTP and SQLite, from any language |
