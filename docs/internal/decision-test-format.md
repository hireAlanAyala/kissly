# Tests are written in `.test`, and calculations in code

Owner, 2026-12-28: the test format stays, and its faults are mended. This page
says what keeping it costs, what dropping it would cost, and what would make us
ask again.

## The decision

- **One rule for where a test goes.** Does it need a person, a request, the
  clock or a row? Write a `.test`. If not, test the function in the project's
  own language, beside the function.
- **One command.** `check` runs both and gives one result (`unit_tests` in
  `.framework`).
- **Nothing may be left out to save typing.** Writing is cheap now. What a test
  does not check, it must not pass over in silence.

## Why it stays: reading is what costs

An agent writes a hundred tests for almost nothing. Someone then has to believe
them. A `.test` has no loop, no condition and no helper made of code, so a test
cannot pass for a reason hidden in one. Test code has to be read with that in
mind, every file.

This is the reason that carries the decision. The others are smaller than they
look once code is cheap to write; the tables say so.

## Keeping it

| For | How strong |
|---|---|
| It is read as what people did and saw | Strong. The deciding one |
| `check` reads the steps: it learns from them what to send, takes out the steps a failure does not need, and fills `audit.txt` | Strong. Code could be recorded as it runs, but a recording is not the test a person keeps |
| The same tests for a TypeScript and a Python application | Middle. Agents could write the calls for each language; keeping them the same for years is the work |
| A mistake `check` finds is kept as a test of the same form | Middle. It could be written out as code |

| Against | What we do about it |
|---|---|
| It will always lack something: eight words were added in two days | The rule for new words, below |
| It has no loops and no arithmetic | Calculations are tested in code |
| Two places to write a test. A reader new to it was sure of 6 places in 12 | The one rule above, and one command |
| Nobody knows it before they come to Kissly, and editors do not help | The guide, and errors that show the right line |
| We keep a parser, a printer, fuzzers and their pages | Accepted |

## Dropping it for code

| For | Against |
|---|---|
| One way to write a test, in a language the developer knows | Every test must be read for what its code hides |
| Loops, helpers and arithmetic are there | About 12 calls to build and keep alike in every language |
| Editors and debuggers work | `check` can read a run, and not a test: found tests, shorter failures and `audit.txt` need another way |
| No words to design | Every test written so far is rewritten |

It would be the better choice if Kissly were for TypeScript alone and people
wrote each test by hand.

## A new word

A word is added only when both hold, beside `decision-new-primitives.md`:

1. It names something that happens in the world, or that a person can see.
2. No test can say it with today's words.

Never to make a test shorter. Loops, conditions and arithmetic are never added.

## What was too quiet

| Fault | Mended by |
|---|---|
| `given` may be left out: a wrong amount is told to a worker, and the test passes | It is required. `check` fails and shows the line to add |
| `hides "39.98"` passes when the text is misspelled | It fails unless a test shows the same text |
| A calculation's test can fail while `check` passes | `check` runs both |
| A row from before a rule changed cannot be tested | A test begins from kept rows (`from`) |

## What it does not do

`check` sends its own requests in other orders, twice, as someone else and with
other amounts. It does not send two at the same moment, or stop the server half
way through a test's steps. The framework's own tests do that for the framework.

## When to ask again

Each test that someone could not write is noted here, with what they wanted to
say. If several need an answer to decide the next step, or need the same thing
said by a program, the choice is opened again.

| When | What could not be written | What was done |
|---|---|---|
| 2026-12-28, the booking application | Thousands of ways to split a refund | Tested in code, on the function. Right by the rule |
| 2026-12-28, the same | A booking made under the old terms | `from`, built. Below |

## What is in the format, and what is not

The owner, 2026-12-26: yes to the format, and to building it before `check` makes
up its own requests. What a test may write is in `../guide/testing.md`. What
was decided about it:

- **Never added**: loops, conditions, arithmetic, patterns, a step that writes to
  the database, a handler replaced by a stub. An application that outgrows
  this gets a client in its own language over the same runner; the format does
  not grow. "Includes" stood in this list and was taken out openly: a list of
  steps is one (`decision-repeat-checks.md`).
- **One type of step**, for a written test and for a run `check` makes up, so that
  a failing run is saved as a test. The text is that type's printer and parser.
- **A new id is made only by a request or a worker's data.** A `$name` first seen
  in SQL is a slip, and is refused.
- **A test never approves what the code does.** To write a test from a recorded
  session, or to rewrite what is expected to what the code does now, may come
  later as an explicit act and never by default. Neither is built. A test made from
  recorded requests may hold personal data: the tool never commits it.
- **The clock stands still** except in `after`, a later `at` and `ends timed
  out`. A test begins as if each cron had just run: were they due at once, as at
  a server's start, every cron would run inside every test's first step.
- **A cron can be late, and nothing else**: `<cron> runs 20s late`, by at most its
  interval, or five minutes if that is longer, since no server makes one wait
  more. Not built: a cron made early, a cron stopped, and a shift for each cron
  by default (hidden, and every `after` counted by hand would move).
- **`shows` reads what CSS hides as shown**, so that a `hides` errs to failing.
- **Each test has a database and a handlers' process of its own.** That process
  is a quarter of a second of processor time, which is most of what a test costs.

### The end of a test

**A worker that still runs when the test ends fails it, when a step of the test
asked for it. One that the clock asked for may run on** (2026-12-28).

*Why there is a rule.* A request that asks for a worker it should not, a second
charge or a mail to somebody who declined, fails every test that sends it, though
none was written about workers.

*Why not for the clock's.* Every test that let time pass ended in `after 50s` or
`after 20s`, found by counting the second in which every worker had timed out and
no cron had yet asked for the next: 55 of the booking application's 100 tests.
A changed retry time broke tests about something else. And the wait tested
nothing, as it let the worker time out in silence. So that nothing passes in
silence, `audit.txt` names each worker left running so.

*Turned down.* The end of a test ends what still runs, and lets the crons run once:
the random runs do that already, and a written test would fail for a reason that is
not in it. A note after each run: the same lines every time are not read. No rule:
the second charge above would pass.

*Two questions for the owner, neither built:*

1. A worker that names no action cannot be said to end well, and a test that asks
   for one fails at its end. Developers gave such workers an action for the
   test's sake. Recommended: `send_code $mail ends returned`, which is what the
   function did, as `threw` is. It waits (`decision-new-primitives.md`).
2. An action that a worker's end runs, and that fails an `assert`, cannot be a
   step, since the `->` wants a status. Recommended: do not add it. It would make
   an `assert` a second kind of status, and a status with `keep: true` says it better.

*Two things the shop's tests met, not mended:* two runs of one worker for one id
cannot be told apart by a step, so the line is refused as ambiguous; and when a cron
has deleted what a step needs, the failure does not name the cron (it says when
each table was last written, and not which tables the failed action read).

## An element of a page: CSS selectors

Owner, 2026-12-29, who chose the words: `shows button:disabled "Pay"`,
`hides #cancel`, `shows 3 #rooms li`. Built; `../guide/testing-pages.md`.

- **Selectors, and not text held against the HTML.** `disabled` and `disabled=""`
  are one thing to a browser and two texts; an added class would break a test when
  nothing is wrong; a text cannot say "inside this". The count is the one word
  that is ours.
- **What the page hides never matches.** A selector that asks for `[hidden]` can
  never match, and is refused.
- **A misspelt selector must not pass.** `hides #cancle` holds on every page, so a
  `hides` needs some test to show the same selector, with its text when it has one.
  The same selector is the same text: nothing knows without a page that
  `button[disabled]` is `button:disabled`, and a rule that guessed would pass a
  misspelling. Selector and text must be shown together, not one in each of
  two places.
- **`hides` takes no count**: "not exactly three" is nothing a person sees.
- **One program answers for an open page and for an answer.** A second HTML parser
  and CSS engine in Zig was turned down: two engines that must agree are where
  tests pass wrongly.
- **A `$name` in a selector is a value and never syntax**: it is escaped, or refused.

Not built: a word for a signal's own value (what the person meets is tested; it
waits for a page where nothing shows it), and one for "it is there and not seen"
(`hides` passes when the element is absent too). **The style sheet is taken on
trust**: a piece hidden by a class reads as shown, and the guide says so.

## Rows from before a rule changed: `from`

Owner, 2026-12-28. Built: `from kept/0001_january.sql` begins a test with rows as
the tables were after a named migration, and the later migrations run on them.
`kissly check --keep` writes the file, from a test on that day's code
(`../guide/testing-kept-rows.md`). The mistake it is for came in two of two rule
changes, once in money: old bookings got the new terms, and 134 tests passed.

| Another way | Why not |
|---|---|
| Migrations from an earlier schema, with rows written by hand | No action made them; and a rule changed only in code has no migration to stand at |
| A kept database file | Cannot be read in review: 188 KB where the text is under 1 KB |
| A kept request played again | It gives handlers the rows of the text: no query and no migration runs |
| Code, or plain SQL on today's tables, that prepares rows | Today's idea of an old row: it writes `terms = 1`, which is what the migration was to prove |
| A step that writes a row | The same, at any point of a test |
| The old code, built and played by `check` | A second version of handlers, SDK and maybe `kissly` in one run |

What it cannot do: begin while a worker runs (workers are not rows yet), stop a
file written by hand, or begin from a live site's rows. A file is removed together
with its test and the old branch when no old row is left on the site.

**A driver in ordinary code was not built.** It would need a call for each step in
each language, kept the same as `.test` for ever, and `check` could not read what it
played: no line in `audit.txt`, no shortened failure, no found test. The ways
out are there: a function's own test for thousands of values, kept rows for the
past, and the real server over HTTP. If it is asked for again: steps as text down a
pipe, and a line of JSON back for each.

**A field renamed touches many tests.** Measured once: 407 lines in 124 files, 353
of them the one request that began most tests. Nothing was built for it. The guide
says that the request most tests begin with belongs in a list of steps.

Left: random runs that begin from kept rows (`../plans/roadmap.md`).
