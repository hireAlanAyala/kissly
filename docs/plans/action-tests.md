# Plan: written tests, run by `kissly check`

A developer states "cancel the order, and the stock is back" as steps,
and Kissly plays them against the project's real handlers and a real
database, in the simulated server. Not built.

The owner, 2026-12-26: yes to the format below, to building it before
`check` makes up its own requests, and to nothing new for testing a
function alone: helpers are the language's own test tool's, and one
recorded call is `replay`'s. Designed that day in a session of its own;
TigerBeetle's reader and the architecture chat both said build it.

```
test: the stock is back after a cancel

ann POST /products {"id": "$lamp", "name": "Lamp", "price_cents": 1999, "inventory": 5}
    -> create_product ok
ann POST /orders {"id": "$order", "items": [{"product_id": "$lamp", "quantity": 2}]}
    -> create_order ok
charge_payment $order ends payment_declined {"reason": "card refused"}
    -> ok

bob POST /orders/$order/cancel
    -> cancel_order not_found
    shows "Order not found"

ann POST /orders/$order/cancel
    -> cancel_order ok
expect SELECT inventory FROM products WHERE id = $lamp
    -> 5
```

## The words

- **`test:`** its name. One test in a file, `tests/*.test`.
- **A request**: who, method, path, body. A name is a browser with its
  own cookie. `$lamp`, first used, is a new id, the same in every run.
- **`->`** what is expected: the action and its status; for a worker's
  end, the status of the action it named; for `expect`, the row.
- **`shows "..."`, `hides "..."`** what the page says and does not. The
  database can be right and the page wrong.
- **`<worker> <id> ends <action> {...}`**, or `ends threw`, `ends timed
  out`, `ends no answer`.
- **`given {...}`** what the worker was told. Under a worker's end, before
  the `->`, and never required (owner, 2026-12-27; not built).
- **`expect SELECT ...`** for what no page shows.
- **`let code = SELECT ...`** a value to use later.
- **`ann packs $photo jpg 48213 private`** a file that a page's `pack` has
  sent; `private` or `public`, always said (owner, 2026-12-28;
  `pack.md`).
- **`at 2026-12-26 10:00`, `after 10m`** the clock, which stands still
  otherwise.
- **`end_overdue runs 20s late`** one cron's next run, that long after
  it is due (owner, 2026-12-28).
- **`ann plays sign_in {"email": "..."}`** the steps of
  `tests/sign_in.steps`, done by Ann (owner, 2026-12-27).

Never added: loops, conditions, arithmetic, patterns, a step that writes
to the database, a handler replaced by a stub. "Includes" stood in this
list too. A list of steps is one, amended openly: why, in
`../internal/decision-repeat-checks.md`. An application
that outgrows this gets a client in its own language over the same
runner; the format does not grow.

## What it must hold

- **One type of step**, which `check`'s own requests use later, so that a
  failing run it finds is saved as a test (`tests/found/`). The text is
  that type's printer and parser, held by a round-trip fuzzer. Bounded.
- **Refused before it runs**, in the build's manner: a path no action
  has, an action the path does not reach, a status it never returns, a
  worker or an ending it does not have, SQL that does not prepare, more
  than one row with no `ORDER BY`. The body is not checked.
- **A worker still running when the test ends fails it**, unless the test
  ends it, when a step of the test asked for it. One the clock asked for
  may run on (2026-12-28: "The end of a test", below). Two running for
  the same worker and id are refused as ambiguous until a test needs to
  tell them apart.
- **Time runs what falls due, in order**: crons at each of their times,
  as in production and with no catch-up it does not have; a worker past
  its timeout ends. The runs of one step are bounded, and printed when
  the test fails.
- **A failure shows** the line, what was found, what the step wrote, and
  how to run that call again.
- **A run made from recorded requests may hold personal data**: it is
  kept, and never committed by the tool.

Later, and only as explicit acts: a test written from a recorded session,
and expectations rewritten to what the code does now. Never by default:
it would approve whatever the code did.

## Read narrowly

Where the format above leaves a choice, the narrower reading is built;
each can be widened later without breaking a test.

- A step begins its line and what is expected is indented under it, one
  line each. There are no comments. Names are lowercase, as an action's.
- Every request, worker's end and `expect` has a `->`. A failed end names
  the worker's failure action too: `-> payment_failed ok`.
- A row's values have commas between: numbers, `null`, words, or text in
  double quotes. `5` and `"5"` and `5.0` differ, as in SQLite. No row is
  `SELECT count(*)` and `-> 0`.
- `$lamp` is a whole value in data and in SQL, never part of a text. In a
  path it may stand anywhere.
- Only a request, or a worker's data, makes a new id. A `$name` first
  seen in SQL or as a worker's id is refused: it is a slip.
- `let` takes one column. `after` is one number and `s`, `m` or `h`.
  `at` is UTC and whole minutes, and sets the start only as the first
  step; a test begins at 2026-01-01 00:00 otherwise.
- A test begins as if every cron had just run: each is first due one
  whole interval after the test begins, and only when a step lets time
  pass. Were they due at once, as at a server's start, every cron would
  run inside every test's first step. From there they are as in
  production: the interval counted from the end of a run, a longer wait
  after one that failed, one at a time.
- A test keeps all crons together unless a step says otherwise: crons of
  one interval run in one instant, which no server does. `<cron> runs
  <time> late` moves one: its next run comes that long after it is due,
  once, and its later runs count from that run, so it stays behind. It
  holds nothing open and has no `->`. A second line for a run that has
  not come takes the first one's place. The time is 1 second at least
  and at most the cron's interval, or five minutes if that is longer:
  the longest a server's schedule makes a cron wait (`cron.zig`), so a
  test shows nothing a server does not. A name that is no cron is
  refused with the project's crons, a line with no time with what to
  write. Not built: a cron made early, a cron stopped, a phase for each
  cron by default (a hidden default, and every
  hand-counted `after` would move).
- Time passes in `after`, in a later `at`, and in `ends timed out`, which
  takes the rest of the worker's timeout. It goes from one thing due to
  the next, and each runs at its own time. One step causes at most 800,000
  runs, more than three crons of every ten seconds have in 30 days (it was
  50,000 until 2026-12-29, and applications were changed to stay under
  it); past that the step fails and says so.
- A worker's end gives the action it names the id the worker was asked
  for with. The step fails when that worker does not run for that id,
  or runs twice for it, and says which do run.
- `given` is one line, the whole of the data the action passed: a field
  too many, one missing or another value fails the step, which shows both.
  The order of fields does not matter. A `$name` in it must be known
  already. It states what the application asked for, not what the worker
  then did with it: a worker's own code does not run in a test.
- A worker still running after the last step fails its test at the step
  that asked for it, with the lines that would end it. Not one the clock
  asked for: a cron's run, or the action of a worker that timed out while
  time passed.
- `shows` and `hides` take their text as it is: one with a known `$name`
  in it is refused, since its `hides` could never fail.
- What they look at is the text a person reads: of the page, or of every
  part an answer places, with its tags gone, its `&amp;` read and its
  spaces made one, and the texts its signals and its `js` calls carry.
  Text in a tag's `alt`, `title`, `placeholder`, `aria-label` and shown
  `value` counts; a script, a style, a comment and any other attribute do
  not. What CSS hides counts as shown, so that a `hides` errs to failing.
- A request is sent as the page's own script sends one, with its page's
  number, so that every answer an action gives can be given; a project
  whose pages use no client code is sent plain requests.
- The first step that does not hold ends its test, and no other test. A
  step fails too when anything in it threw or was refused by the
  database, whatever it expects.
- What passes and may prove nothing is said in one line each, after a
  run that passed, and fails nothing: a `hides` whose text no page of any
  test said; a field that an action only ever refused; an action never
  answered `ok`; a `$name` written once that is a letter from another.
- A list of steps (`tests/<name>.steps`, in `tests/` itself) begins
  `steps: ...`, and its person is `they`, whom only a list has. Nobody
  else acts in it, and it plays no list. It is given texts, numbers and
  `$names`; `true`, `null`, lists and objects are refused.
- Every `$name` of a list is one that its own `let`s and `packs` make, or a
  value it is given.
  A new id is given as well, `"order": "$order"`: made in the list, a
  value forgotten would silently become an id.
- A list's steps are put in the test's place of the line that plays them
  before the run (`src/check_lists.zig`), with each value written as JSON,
  SQL or a path writes it, and its `let`s under names of their own. So the
  runner, the requests `check` makes up and the count of steps have only
  steps, and know no lists.
- `audit.txt` names the list, once, for what its steps reached: `reached by
  sign_in.steps`. Twenty tests that sign in are not twenty tests of it,
  and a rule that only a list reaches is found by its name.
- Each test has a new database and a handlers' process of its own, in UTC
  and `en_US`. What a failed test left stays in `framework/check/runs/`,
  where `replay` and `failures` read it.

The owner, 2026-12-27, after the booking application's 71 tests: the
format stays as it is, with `given` added. TigerBeetle's reader had asked
for it before any of this was built ("which worker was started, and with
what data"); the first half was built and the second left out. It is
optional, and the auditor's page says "not tested" of a worker that no
test gives one for.

## The end of a test

2026-12-28, after three applications. Every test that let time pass ended
in `after 50s` or `after 20s`, found by counting the second in which every
worker had timed out and no cron had yet asked for the next: 55 of the
booking application's 100 tests. A change of a retry time broke tests
about something else, and most of one agent's repeated edits were these
lines.

**Why the rule is there.** A worker is work the application asked for, and
a test that says nothing of its outcome tells half of what happened. And
what makes it worth its trouble: a request that asks for a worker it
should not (a second charge, a mail to somebody who declined) fails every
test that sends it, though none was written about workers.

**What it never caught.** A worker a cron asked for. The wait at the end
did not test it: it let the worker time out, in silence, and stopped
before the next. A cron that asked for a worker it should not passed
every such test.

**Built, with no new word.** The end of a test asks of each worker that
still runs who asked for it: the log entry that recorded it says whose
commit it was.

- A step of the test: its request, or the action that an end it gave a
  worker ran (the named action, or the failure action of `ends threw`,
  `no answer`, `timed out`). The rule stands, and the failure says so as
  before.
- The clock: a cron's run, or the action of a worker that timed out while
  time passed. The test passes.

So that nothing passes in silence, `audit.txt` has a line for each worker
left so: `rule send_mail left running src/send_mail.ts at the end of
cancel_late.test, close_room.test and more`. It is in the committed list,
beside the worker's `given` line, which names the tests that do state what
it was told. A worker newly left running is a new line in review.

Considered, and not built:

- **The end of a test ends what still runs, and lets the crons run once**,
  as a run of `check`'s own does. It would test the failure actions on
  every test's last rows. But the random runs do exactly that already, in
  every ending, and a written test would then fail for a reason that is
  not in it.
- **A note after each run.** The same lines every time are not read.
- **No rule at all.** Loses the second charge above.

**For the owner: two things need a word.** Neither is built.

1. *A worker that names no action cannot end well.* Its good end runs
   nothing of the application's, so there is nothing to expect, and no
   line says it. Left alone it times out in the next `after`, and its
   failure action runs. Developers gave such workers an action for the
   test's sake.

   ```
   send_code $mail ends returned
   ```
   ```
   send_code $mail ends
   ```
   ```
   send_code $mail ends well
   ```

   Recommended: `ends returned`. It is what the function did, as `threw`
   is, and reads beside it. It takes no `->`, since no action runs, and
   may have a `given`. A bare `ends` looks unfinished, and `well` is a
   judgement where the others are facts. Once there is a word, a worker
   with no action that a step asked for is held to the rule like any
   other; until then it fails its test at the end, as today.
2. *An action that a worker's end runs, and that fails an `assert`,
   cannot be a step*: the `->` wants a status. "The company confirms
   another amount" as an `assert` is untestable. Developers made it a
   status with `keep: true`, which is better, so this may need nothing:

   ```
   charge_card $a ends charge_paid {"amount": 1}
       -> charge_paid failed
   ```

   Recommended: do not add it. A step that expects a failure would make
   an `assert` a second kind of status.

## Order

- [x] A list of steps that tests play (`src/check_lists.zig`): parser,
      printer, checks, failures, notes, `audit.txt`, the round-trip
      fuzzer, the guide, and the shop's two tests that sign a person in
      twice.
- [ ] `given`: parser, printer, checks before the run, runner, notes, the
      round-trip fuzzer, the guide, and the shop's tests that start a
      worker.
- [x] The simulated server for any project, carried by the CLI
      (`src/sim_project.zig`, `src/check_main.zig`): a program of its
      own beside the project's server, which does not change. Debug,
      17 MB. The whole command, on a project already checked once: 1 s
      after a change to what a handler does, 4 s after one the server is
      compiled with (an action, a query, a page's client code); the
      first on a machine, 15 s, as `build`'s.
- [x] Steps, the parser and printer (`src/check_steps.zig`), and the
      checks before a run (`src/check_before.zig`). `check` reads
      `tests/*.test` and refuses the wrong ones.
- [x] The runner (`src/check_run.zig`): requests, `->`, `shows`, `hides`,
      `expect`, `let`; what a failure says (`src/check_failure.zig`), and
      what a passing run may not prove (`src/check_notes.zig`).
- [x] Workers' ends, the clock, crons (`src/check_run.zig`, on
      `src/sim_project.zig`'s `time_pass`).
      The whole command on the shop: 0.8 s for one test, 7 s for 100 of
      6 to 12 steps. A step takes about 1 ms; the rest is a handlers'
      process for each test, 0.25 s of processor time, which cores share.
- [x] The example shop's rules as tests (`examples/ecommerce-ts/tests/`),
      one for each rule. Each rule bug that #124 fixed, put back, is
      found by the build or by the test that states the rule. Its Zig
      end-to-end tests of the same rules (`src/project_tests_shop.zig`)
      stay for now, though these hold them.
- [x] The guide: `docs/guide/testing.md` and the pages beside it
      (`testing-workers-and-time.md`, `testing-check.md`), whose tests
      are run (`docs_check.zig`, `code_files`).

Met in writing the shop's tests:

- The shop takes only the thumbnail of a product's latest image. The way
  to break that is a worker that is still busy with the older one: two
  runs of one worker for one id, which a step cannot tell apart.
  `image_of_another.test` has a run name an older image instead.
- A code that a cron has deleted is `invalid_code`, and nothing in the
  failure names the cron. The "wrote" note has when each table was last
  written, but not which tables the failed action read: the server
  drops that with the request. It can be had from the queries the build
  has read, some 40 lines of `check_run.zig`, for an action of one round
  trip; more for one of two.
