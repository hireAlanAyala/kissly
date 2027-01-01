# Plan: `kissly check`, the application's own simulator

**Built, 2026-12-27 to 28**, but for what "The order" still has open: a step that
`audit.txt` does not have, `maybe`, and runs that go on until stopped. What is open in
the whole: `roadmap.md`. For a developer: `../guide/testing-check.md`.

What a developer gets to test their business rules without writing test
code: the framework plays users against their handlers, and their rules
are SQL queries that must return no rows. Why it is owed:
`docs/internal/decision-correctness-tools.md`.

Designed 2026-12-25 in a session of its own, reviewed by TigerBeetle's
reader and by the architecture chat; both said build, with changes.

## The owner's rulings, 2026-12-26

1. **The command is `kissly check`**, apart from `build`, so that a
   build stays fast.
2. **Rules live in `rules.sql`, beside `schema.sql`** (later, not in the
   first version: below). A rule is a query
   that returns the rows that break it: SQL, so it is the same in every
   language and needs no library.
3. **`before.<table>` is that table as it was one commit before**, so a
   rule can speak of a step ("paid stays paid") and not only of a state.
4. **`check` fails when it no longer reaches something it used to
   reach.** The list of the statuses reached is committed with the
   project, so a new project does not fail on its first day.
5. **Users get round-the-clock runs**: `check` can keep going with new
   seeds until it is stopped, keeping each failing run it finds. The same
   tool, not a second one. How it is asked for is not ruled. (The
   framework's own round-the-clock fuzzing stays deferred.)

```sql
-- rule: paid stays paid
SELECT a.id FROM before.orders b JOIN orders a USING (id)
WHERE b.payment_status = 'paid' AND a.payment_status != 'paid';
```

## What belongs in it

The owner, 2026-12-27: yes to all of this section.

**One command, seconds by default, deeper when it is left running.** All
of it answers one question: do my rules hold, and would we notice if they
did not? What does not help to answer that goes somewhere else.

| | What it does | How long |
|---|---|---|
| `kissly check` | Plays the written tests, and a small number of random requests | Seconds, after every change |
| The same, left running (ruling 5) | More random requests with new seeds; then breaks the project's rules, one at a time, and names each that no test noticed | Until it is stopped |

- **Breaking rules is not in the short run.** It plays the tests once for
  each rule it breaks: for the 88 planted by hand in the booking
  application, at 25 seconds each, over half an hour one after another.
  It is there because repeating a check in every action is safe only if
  each copy has a test (`../internal/decision-repeat-checks.md`): of those
  88, 16 passed because nobody had written the test.
- **What is broken**: a refusal that never happens, an `assert` or a
  constraint that is not there. More kinds (a comparison off by one, a
  condition left out of an `UPDATE`) are to be settled when it is built.
- **The list an auditor reads is not another job.** It is what `check`
  writes down after a run.
- **Kept out**: running the real workers (they talk to services, so a run
  would not repeat; `check` can show what a worker was told): built
  since, with the outside ours (`worker-code-tests.md`); measuring
  speed, and advice about style. Errors in the code are the build's.

Not ruled: how it is asked to keep going.

## The design the reviews left

- The simulated server, with the project's real handlers behind it on
  the pipes `replay` uses. A seed repeats the run. Workers do not run:
  the driver decides how each one ends, and when.
- Inputs are inferred: the build's operations and statuses, requests
  recorded under `dev`, and changes to them by their JSON structure. Ids
  created in a run are used again in it. Recorded requests are never
  committed by the tool: they may hold personal data.
- A failing run is shortened in the first version, and kept as steps and
  decisions, not as a seed.
- The report says what was not reached and which rules never had a row
  to look at. A pass means that nothing broke in what was tried.
- A run ends quietly: the faults stop, workers and crons finish, and
  what is stuck then is a finding. Some runs that pass are run twice.
- Rules run in `check` only, never in a production server.

Left out for now: a table of the workers' runs for rules to read
(`check_runs`), a check of who owns a row, a ban on ids of all zeros.

## Whose the business rules are

The owner, 2026-12-26: an application's business logic is not the
framework's. The framework gives correctness primitives, and developers
compose them inside their own business rules:

- `assert` in a handler: what must be true here.
- `CHECK`, `UNIQUE`, `REFERENCES` in the schema: what a row may be.
- `.expectRows(n)`: how many rows a write changes.
- Statuses, every one of which has an answer: the build holds it.

They stand in the handlers and the schema, in production too. `check`
adds no rule of its own to them. It sends the requests, crashes and
retries nobody thought of until one of them fires, then shows the
shortest way there. It never knows what a rule means.

So a rule sees tables only. A table with the request in it (`step`) and
rules for the end of a run were proposed and dropped: a rule about what
one action should do is that handler written twice, and its place is an
`assert` in the handler.

**`rules.sql` and `before.` are not in the first version** (the owner,
2026-12-26). They wait until a real application has a rule none of the
primitives can hold (a total across rows, a step from one state to
another). Rulings 2 and 3 say what they are when that day comes.

## The list an auditor reads

The owner, 2026-12-26: yes to all three parts below. Of the mission's
writing, testing and auditing (`../internal/mission.md`), auditing had no
tool. An auditor asks what the rules are, whether they are tested, and
what changed since the last time. `check` answers from what the developer
already wrote. **No new syntax, and nothing to declare.**

It is the committed list of ruling 4, grown, so a rule that goes away or a
new step is a changed line in review. Shapes, not final wording:

```
cancel_order                      src/cancel_order.ts
  order_paid        tested        cancel_charged.test
  not_found         NOT TESTED
  assert line 34    NEVER RUN

orders.payment_status             steps seen; 5 handlers write it
  create_order      (new) -> charging      order_paid.test
  payment_charged   charging -> paid       order_paid.test
  payment_charged   unknown -> paid        late_answer.test
  payment_declined  charging -> declined   card_declined.test
  mark_paid         NO TEST REACHED IT
```

**It is a text file, committed, one fact on a line** (2026-12-27,
`../internal/decision-plain-text.md`), not the headings sketched above:
each line has its action or column in it, so that `grep cancel_order` and
`grep "NOT REACHED"` give whole answers and git shows what changed.

```
rule   cancel_order order_paid              reached by cancel_charged.test
rule   cancel_order not_found               NOT REACHED
writes orders.payment_status cancel_order   src/cancel_order.ts
step   orders.payment_status charging -> paid   payment_charged   order_paid.test
```

1. **The rules, and what tested each**: every status an action can
   answer, every `assert`, every constraint of the schema, with its place
   and the tests that reached it. Those none reached are named.
2. **The steps seen**: for a column whose `CHECK` lists its values, each
   change from one value to another that was seen at a commit, the action
   that made it, and the test that proves it. A row made or deleted is a
   step too. It is the application's state machine, drawn from what the
   code did.
3. **Who changes what**: the handlers that write a column, from the SQL
   the build reads, so also those no test ran. Since 2026-12-31 also who
   reads it (below, "Who reads a column").

Three is known from the code and is whole; one and two say what was seen,
and are as good as the tests and the random requests. Neither knows that
a step is wrong: a person does. A rule nobody wrote is not in it, and
"tested" means that a test got there, not that the rule is right.

**Five rules for it** (the advisers', approved by the owner, 2026-12-27):

1. **"Steps seen", never "allowed steps".** The list says what the code
   did. Read as what it may do, a wrong step becomes accepted history.
   A handler that writes the column and was never seen to, and a value
   never entered or left, are named, so that a missing step does not read
   as an impossible one. What migrations and database tools do is not
   seen, and the page says so.
2. **A new step fails `check` until a person accepts it**, as a changed
   snapshot does. This is stricter than ruling 4, under which what is new
   never fails: that stays so for statuses and for `maybe`.
3. **Only written tests write the list.** They repeat exactly. A random
   run that finds a step not in it fails, with its seed and the step; the
   developer fixes the handler, or saves the run as a test, which adds
   the line.
4. **Each step names the test that proves it.** `unknown -> paid` alone
   hides who, how much and on what evidence.
5. **The rules and the writers are built first**, the steps after them:
   the list of who writes a column comes from the code and is complete,
   and what was seen never is.

**Built** (2026-12-27): `audit.txt`, beside `schema.sql`
(`src/annotation_audit.zig`, `src/check_audit.zig`,
`src/check_audit_list.zig`; for users, `../guide/testing-check.md`). What the
rulings left open:

- **Accepting is moving a file.** A list that waits is
  `framework/check/audit.txt`, and `mv` puts it in place. No flag.
- **A constraint is "held by the database", with no test named.** A run
  that passes never broke one, so no test could be. NOT NULL is left out.
- **An `assert` is named by its file and condition**, not its line, which
  every edit would move.
- **At most three tests on a line, then "and more"**, and no count.
- **A step is the net change of one commit**, read by replaying the
  test's log, so an upsert, a trigger and a cascade are seen as they are.
- **Only a run of all the tests, all passed, writes it.** A status that is
  gone from the code is a changed line, and fails nothing; one still there
  that no test reaches any more fails.
- **Workers**: "tested" of what a test says one was `given`. The asserts
  in their own code say that it does not run in a test.

**Who reads a column** (owner, 2026-12-31). `writes` lines said who changes
a column, and no line said who then goes by it: `reads` lines do.

- **SQLite's own word on each statement**, as `writes` is
  (`src/annotation_audit.zig`). So `SELECT *`, a view, a trigger and a foreign
  key are in it, none of which a search for the column's name finds.
- **Each statement is asked about twice**, without foreign keys and with them.
  What only the second reads is said to be read `through a foreign key`.
- **A query that reads no column**, `SELECT count(*)`, has a line for its table.
- **A column that nothing reads** has a line that says so.
- **Not in it**: what the code does with the value, the actions written in Zig
  (each has a `note` line), and what `migrate` and other programs read.
- **The first run of a newer Kissly adds these lines, and nothing waits.** Only a
  step nobody accepted and a rule no test reaches any more do.

**What a line may say** (2026-12-28, after two applications were built
with it). The list is read for the rules no test would notice, and four
things in it misled. One principle mends them: a line says what was seen,
in words that cannot be read as more, and where `check` knows that a test
would not notice, the line says so.

- **`tested by` claimed more than was looked at** (owner, 2026-12-28). The
  list says `reached by`, and `NOT REACHED` for `NOT TESTED`. Measured on
  the second booking application: of 22 planted faults that no test
  found, the action of 21 had every status "tested by" a test. That a
  test got there is all `check` knows, and the word now says that. A list
  committed in the old words is read as it was meant (`marks`), so the
  next run changes the words and nothing waits.
- **`reached by` read as "well reached".** A line now ends `, once` when one
  step of all the tests got there: a word, not a count, that changes only
  when a second step does. An `assert` is `ran in`: it held there. However
  many tests are named, none met the case it refuses, and no test can
  expect one to fail; one fault was an `assert` that many tests ran and
  none had ever met.
- **`refund_card given` was tested, and a half refund sent as the whole
  charge got through.** Every test that stated the refund's data gave the
  whole charge back, so the amount owed and the amount paid were the same
  number. `check` now reads the worker's row (the row whose key is the id
  the worker was asked for with) each time a test states a `given`, in the
  replayed database as it was then. A field whose value that row held in
  two columns every time is named: `NOT TOLD APART: refunds.amount_cents,
  refunds.paid_cents`. Only the worker's own row is read, and only columns
  of one row are paired: values that agree across tables are copies by
  design (a key and what refers to it), and would be lines nobody can
  clear. In the booking application this gives one line, the fault.
- **`NOT TESTED` from the accepted list, after the tests had passed.**
  While a step or a lost line waits, `audit.txt` is now written all the
  same: what the tests reach now, with each line that waits marked `NOT
  ACCEPTED`. The next run reads the marks and waits for the same.
  Accepting is still the `mv`.
- **The message cut the list, and the files had to be compared by hand.**
  Twenty are shown as before; `grep "NOT ACCEPTED" audit.txt` has every
  one, so nothing is compared. Lines that differ only in the tests they
  name still change when a test is added: three names by order of name is
  kept, and any other choice changes as often.
- **A worker's end that nothing follows** (the owner, 2026-12-28): a named
  action that answers a status other than `ok`, without `keep: true`,
  saves nothing, and the failure action does not run. One line for each
  such status, from the code: `rule charge_card ends charge_paid ignored
  ... nothing saved, and `charge_unknown` did not run`. No `sent
  again` lines: dropped.

What it still cannot say is whether a test would fail if a rule were
broken. `, once` and `NOT TOLD APART` are the two cases it can see without
breaking anything. The measurement of conditions that decide nothing
(`kissly-break-count`, 139 of 364 in the booking application) is the
other half, and is the run that breaks rules.

Its known weakness: if accepting becomes a habit, the list is decoration.
And numbers (stock, balances, refunds) matter more than states, and it
does not show them. The first thing to look at after the booking
application is therefore `rules.sql` (above): a query that must return no
rows, such as "paid orders equal charges". An idea for later: compare the
steps in production's log with the list. One that no test took is the best
find of all; whether the log holds enough is not checked.

**No state machine to declare.** Refused before
(`developer-primitives.md`) and again: it would be a second place for a
rule the handler holds, able to disagree with it; many rules are not about
states; and it is one more choice for the developer. Who wants the steps
in one place writes a function and calls it.

**Beside `// writes:`** (`draft_handle-write-ownership.md`, after the MVP
as the owner ruled): that says who may change a column and the build
refuses another; this shows who does, and how. An allowed handler that
makes a wrong step passes the first and is seen in the second. The
booking application is to show whether seeing is enough.

To settle when it is built: SQL whose column the build cannot tell; how an
`assert` is named, since its line moves (as `maybe`: by its file and
condition); a column changed twice in one commit; what is left out so that
the page stays short.

Whether a test would notice each rule broken is found by the run that is
left going ("What belongs in it").

## `maybe`: what must be tried

The owner, 2026-12-26: planned, built with `check` and not before it.

```ts
// Someone buys the very last one.
maybe(product.inventory === quantity);
```

`assert` says what must hold; `maybe` says that both answers are normal,
and that both are to be tried. TigerBeetle has it as documentation ("maybe
one day we plug it into coverage"). SQLite's `testcase()` is the same
thing with the coverage: a condition its tests must see both true and
false, used 1,184 times, mostly at the edges of a comparison, and nothing
at all in a release.

- **It takes true or false, and never fails.** As with `assert`, any other
  value is refused, and it has no message: the line is the message.
- **In a live server it does nothing** but work out its condition. The
  live protocol does not change: only the loop that answers `check` over
  pipes tells what was seen, two bits for each `maybe`, however often it
  runs.
- **The build lists every `maybe`**, in helpers a handler imports too, so
  that one whose line never ran is reported. A project names one by its
  file and condition, not its line, which moves.
- **The report says one of three things**: never run, always true, always
  false.
- **It fails `check` by the same rule as a status** (ruling 4): only when
  something seen before is not seen any more. A new `maybe` never fails.
- **One function in each language**, under the same name.

Not added: `unreachable`, which is `assert(false)`; `ALWAYS` and `NEVER`
(SQLite) and `always` (Antithesis), which are `assert`.

Settled by the owner, 2026-12-26 ("keep maybe as recommended"), after
both advisers were asked:

- **The name stays.** The other candidate, `sometimes`, reads better to
  a stranger, but means "true at least once" where people may know it
  from (Antithesis), which is half of this. Its page opens: "sometimes
  true, sometimes false; `check` tries both".
- **The build refuses it in a worker**, whose code `check` does not run,
  and says where it goes: in the action the worker names, or its failure
  action. A helper that a worker calls too is not refused; called from a
  worker it does nothing and is not counted.
- **It is built after `check` plays workers' ends.** Every order of the
  example shop starts as `charging` and only a worker's end changes that,
  so before then a `maybe` about it would be reported for a gap of
  `check`'s own.

Taken from the advisers, the owner's to change:

- It means the same in a route, a prefetch, a handle, a render and a
  cron's phases. Outside any function, and in the browser's code, it is
  refused.
- One `maybe` is one place in the source, whichever actions reach it: in
  a helper it is a claim about the helper. The committed name is the
  file, the function, the condition, and a number when that repeats.
- Its condition runs in a live server too, and is never compiled away, so
  that code is the same live as it was in `check`. (One adviser would
  have removed it.)
- Refused by the build: any use that is not a statement of its own
  (`if (maybe(x))`), a literal, an `await` in the condition, two on one
  line, more than a fixed number in a project. Allowed: in a loop.
- Something seen for the first time as "never true" or "never false" is a
  note; it is an error only when that side was seen before.

### Looked at elsewhere, and what we take

| From | What | Verdict |
|---|---|---|
| Antithesis, `sometimes` | Must be true once | `maybe`, which asks for both sides |
| FoundationDB, `CODE_PROBE` | The same, counted over many runs | Count over all runs of a `check`, not one |
| FoundationDB, `BUGGIFY` | The code itself asks for trouble at a place | Not a word for developers: `check` makes the trouble, at the places the framework knows |
| Antithesis numeric assertions, Hypothesis `target` | Steers the search toward an edge | Later, and with no new word: `check` can read both sides of a `maybe` that compares two numbers |
| Hypothesis, `assume` | Throws a case away | No: a handler answers every request |
| Eiffel and SPARK, postconditions | What holds after a function | Not now: explored as the after-write check (`decision-application-rules.md`) |
| SQLite, mutation testing | Breaks the code to see whether the tests notice | Later, a tool and not a word: break a handler, and say whether any `assert` or constraint fired |

## Order

- [x] **Do inferred inputs reach real bugs?** Yes, 2026-12-26, on the
      second try. See "What the test of the inputs found".
- [x] **Does the simulated server do what the production server does?**
      Yes, 2026-12-26, for one request at a time. See "What the
      comparison with production found".
- [x] A harness that knows no project (`src/sim_project.zig`), carried
      by the CLI.
- [x] Written tests (`../internal/decision-test-format.md`).
- [x] The list an auditor reads, from the written tests.
- [x] The first version: the driver, the framework's own findings, the
      report of what was reached, shortening, kept runs. See "What the
      first version does".
- [ ] A step a random run takes that `audit.txt` does not have fails (rule
      3 of the list an auditor reads).
- [x] Workers' ends: every ending of every worker, 2026-12-28. See "What
      the workers' endings found".
- [ ] `maybe`.
- [x] The request sent again, and the quiet end, 2026-12-28. No crash is
      played: what a crash is to an application is a worker's ending and a
      request sent again (`check-crashes-design`). See "Twice and late",
      "The request again" and "The quiet end".
- [x] A line in `audit.txt` for a worker ended by an action that answers
      another status than `ok` (nothing saved, the failure action not
      run): from the declared statuses, 2026-12-28, on the branch
      `check-honest`; the two sentences for `../guide/workers.md` ("How a
      run ends") are the branch `guide-gaps-2`'s. The design's `sent
      again` lines are not built (ruled 2026-12-28): from random runs they
      would change with the seed, and from written tests they are too few
      to be worth a line.
- [x] What a line of `audit.txt` may say, 2026-12-28: "What a line may
      say", above.
- [ ] Runs that keep going until stopped.

## What the first version does

Built 2026-12-27, for users in `../guide/testing-check.md` ("Requests you
did not write"). What the rulings left open, the owner's to change:

- **No new flag and no seed.** The seed is made of the project's code and
  its tests, so a run repeats without being told one, and a change tries
  something new. How to ask for more is still not ruled, so nothing asks
  for more.
- **6,400 requests in 32 runs of 200**, eight processes side by side, the
  same on every machine.
- **Inputs come from the written tests**, not from requests recorded under
  `dev`: tests are committed, repeat, and hold no personal data.
  `src/check_random_inputs.zig` is the one place that knows where they
  come from. An action no test sends is sent without data, and named.
- **A found run is a test already.** It waits in `framework/check/found/`,
  is played first at the next check, and `mv` keeps it. No flag. Once its
  mistake is mended it is played as a kept test too, before "keep it" is
  said: it may still need how a worker it asked for ends, or have a request
  that a route refuses now. That is said, in the words a failing test has,
  and no ending is written for the person (2026-12-28).
- **A call answered otherwise when it is asked again** is a mistake in a
  written test too.
- **A handler that ends its process hides no other mistake** (2026-12-31).
  What a run answered before its end is asked again too. A mistake that one
  run does not make a second time is looked for in the others that made it,
  up to eight, before it is said to have come once. And a test is played on
  a new process before it is written: shortened on one that remembers, it
  could lack the requests the mistake needs.
- **Not mistakes**: what the framework had no room or time for.

Measured on the shop with twelve faults planted in it at once, ten seeds:
9, 10, 10, 12, 11, 11, 10, 12, 10 and 10 of the twelve (105 of 120). Eight
were found every time; a price nobody checks nine times; two faults in one
order (the same product twice, more products than its writes allow) seven
times each; a page that breaks on a name without a letter twice. The first
five are written down and the others named, to be written when those are
mended. The shop as it is: nothing.

Time added on a busy machine: 4 seconds for the shop (6.9 to 10.9), and 32
to 45 for the booking application of the trial (71 tests, 61 to 106 and 87
to 119).

On that application, ten seeds: 1 of its 14 known faults (staff cannot
cancel, since the letter's id is taken), and by one seed only. A second one
has the same cause (a room that cannot be closed) and was not reached. The
other twelve break a rule about money, time or words that no `assert`
states, and those a request cannot show by itself. Every seed found one or
two that the list does not have: an id used again that the database
refuses, when a login code is asked for or a room is closed.

## What the workers' endings found

Built 2026-12-28 (`src/check_random_endings.zig`), the first step of "a
worker's every ending, and the request sent again". Every worker a request
asks for is ended `threw`, `no answer` and `timed out`, and in each action
it names that a test ends it with, with that test's data. A run is dealt
the ending it gives a worker first, and gives the next one to each it ends
after: two of the 32 runs at least begin with each.

Two things were wrong before it, and both hid what an ending finds:

- **A mistake in an action a worker's end runs was passed over.** A run
  left out an end whose action did not answer `ok`, and the mistake with
  it. Of five faults planted in such actions the check before this found
  none, in ten seeds.
- **Two orders were told the same charge.** A test's `{"charge_id":
  "ch_1"}` was given to every order a run ended so; the shop's index of
  charges refused the second, and that was reported as the shop's mistake
  (3 seeds of 10). What a worker's data makes new is now made new for each
  end, as a request's is.

Six faults planted at once in the shop's `payment_*`, `image_*` and
`order_email_*` actions, each needing one ending, ten seeds:

| Fault | Needs | Found |
|---|---|---|
| `payment_failed` asserts | a failed charge of an order over 200.00 | 10 |
| `image_failed` asserts | `no answer` | 10 |
| `payment_declined` asserts | a declined order of three lines | 6 |
| `order_email_failed` asserts | `no answer` | 4 |
| `payment_charged` writes no row | a charged order over 200.00 | 3 |
| `image_failed` writes no row | `threw`, a product with none in stock | 1 |

The design asked for 8 of 10 each, and its own three faults (an order
still pending, a cancelled order, an empty reason) cannot be planted: the
shop refuses a cancel while a charge runs, and a worker's data is not
changed (ruled). Why four fall short was looked for before anything was
changed, by counting each run's ends: a check ends `charge_payment` about
130 times, `process_image` about 15 and `send_order_email` 1 to 3, since
few runs complete an order. An ending is given often enough only where the
worker is asked for often enough, and a fault that also needs a rare row
needs both at once. Three ways of dealing (the dealt ending first and then
the run's own weights; the dealt ending most of the time; in turn) came to
the same within what ten seeds can tell, so the simplest was kept. What
moves these is more ends, which the quiet end adds, and reaching deeper
rows, which is the generator's.

The twelve faults of the first version, measured again: 101 of 120 before
and 101 after (10, 8, 10, 10, 11, 11, 10, 10, 11, 10), eight found by
every seed as before. The shop as it is: nothing, ten seeds. Time: none
that can be measured (ten seeds twice, processor seconds 31.3 and 29.5
before, 29.9 and 30.6 after).

### Twice and late

Built 2026-12-28. A run follows a worker on its row (`Pursuit` in
`src/check_random_steps.zig`), by a share of its own of the workers it
sees begin and of those it ends:

- **Late**: one to three requests that name the worker's row, by the
  run's own weights and mostly from the person who wrote to it, and then
  the worker's end.
- **Twice**: after an end, one to three requests that name the row, half
  of them by an action that was seen to ask for this worker in the run
  (learned from which request a worker began after; no table says it).
  When the worker runs again for the same id it is ended at once: the
  same way as before in the first runs, then one further along in its
  endings, so that the runs come to every pair.

Two faults planted in the shop, ten seeds: a second failed charge of one
order (`payment_failed` asserts) 10; a product deleted while its image is
processed (`image_failed` writes no row) 7, and 8 once a run follows from
a fifth to all of the workers that begin, as it does those it ends, and
no longer from none to three fifths. The seven had a cause that was
counted: a check asks for `process_image` about 15 times, a third of them
were followed, and one request in eight about a product deletes it. The
six faults of the endings, measured again with this: 10, 10, 9, 9, 5, 3
(they were 10, 10, 6, 4, 3, 1): a row that is followed is reached
deeper. The twelve: 100 of 120. The shop as it is: nothing.

The fuzzer's stand-in application has no retry, so a second end is tried
by the unit test and by the planted fault, not by the fuzzer.

### An ending run twice: a gap, not built

Found 2026-12-31, when the shop's last answers that nothing reached were looked at one by
one. An action that a worker ends in can run a second time: a machine that loses its power
may keep the action's writes and lose the log's word that it ran, and the next start sends
it again (`../internal/decision-wal-dispatch-crash.md`, "The machine dies"). The action has
to notice, and the shop's do: `payment_charged`, `payment_declined`, `payment_failed`,
`order_email_sent` and `order_email_failed` answer `ignored`.

`check` cuts no power, so it calls those five "a refusal nobody has seen work". An action
that lacks the refusal is not found either. To try it, a run would send an ending again
after it was saved, with the same data.

That a row is gone cannot happen so: a request for a worker whose own save is not in the
database is set aside at the start. So the shop's four actions that a worker names
assert that the row is there, where they answered `not_found`: a failed one sends the
run to its failure action. The three failure actions keep the status. Nothing runs after
them, and one that fails is held, in one of its worker's sixteen places, so an
application that does delete rows would in the end be refused its worker.

### The request again

Built 2026-12-28. A repeat (one request in a hundred to one in ten, by
the run) is the last request, one whose row a later request of the run
wrote to, or one of the last four as before. The request that asked for
a worker is sent again after the worker's end, half the time before each
of the requests that follow its row, so straight after the end or after
other requests wrote to the row. One repeat in five is from another
person: the browser that never got its answer cannot be written in a
test, and a second browser stands in (ruled).

The design's two faults do not measure this step: `order_exists` taken out
of `create_order`, and a `retry_payment` that fails pressed twice, were
found by 10 seeds of 10 before it (the first version's repeats and the
second end) and by 10 after. The shop's own tests catch both, and were
taken out to measure. Two that need a place, ten seeds, before and after:
`create_order` again after its charge ended 10 and 10; `create_order`
again after the order was cancelled 4 and 7 (5 with the asking request
only straight after the end: sending it after the row's other requests
too is what moved it). The second stays under 8 because an order is
cancelled 7 to 11 times in a check: its charge must be declined first.

A cancel that puts the stock back twice (it only saves twice) is not
reported, by any of ten seeds; the shop as it is: nothing.

### The quiet end

Built 2026-12-28. When a run has sent its requests, each worker that
still runs is ended, with the ending whose turn it is; then time passes
once, as long as the longest cron's interval, so that each cron runs on
what the ends left; and what began in that time is ended too. The design
said a day of clock: with the shop's cron of every minute that is 1,440
runs of it for each of the 32 runs, so the time is the longest interval
when that is 64 runs of crons or fewer, and else the shortest.

What it adds in the shop is small, and the design's fault for it cannot
be planted: an action cannot know that its worker was still running at
the end. Counted instead, ten seeds: a run ends most of its workers
itself (four may run at once, and a followed one is ended), so the quiet
end ends 0 to 5 more in a whole check, of about 150. 317 runs of 320 end
with no dispatch left and none held; three leave two or three that no
step can end (an id no step names, or two alike). A dispatch is held when
a failure action does not commit, which is a mistake that is reported
where it happens.

Not covered by a test: that the runs call the quiet end. The generator's
part has its unit test and the fuzzer plays it after every run of its
own; the call in `run_make` is seen only in the counts above.

All four steps together, ten seeds each: the six faults of the endings
10, 10, 8, 6, 5, 2; the two of twice and late 10 and 8; the repeat after
a cancel 7; the twelve 101 of 120; the shop as it is nothing. Time added
to the shop's check: none that can be measured (medians of ten seeds,
twice: 6.2 and 4.3 seconds before, 5.2 and 4.2 after, on a busy machine).

Five of these miss the design's 8 seeds of 10, and are not met:

| Fault | Found | What it needs that is rare |
|---|---|---|
| `order_email_failed` asserts | 6 | a completed order: 1 to 3 in a check |
| `payment_charged` writes no row | 5 | a charge of an order over 200.00 |
| `image_failed` writes no row | 2 | `threw`, on a product with none in stock |
| the repeat after a cancel | 7 | a declined charge, then the cancel |
| a second decline of one order (below) | 6 | one pair of endings in five |

A check that passes does not say these five kinds of mistake are absent:
with one seed it finds the weakest one time in five. Each needs a row the
generator seldom makes as well as an ending, and no dealing of endings
moved them; what would is the generator reaching deeper rows, which is
not part of this work.

### Crons made late

Built 2026-12-28 (owner: yes to `end_overdue runs 20s late`, and to
random runs that make crons late). A written test has every cron of one
interval in one instant, which no server has: there each runs when the
one before has ended, counts its interval from its own end, and waits up
to five minutes after a failure. So an action that trusts what another
cron has written by now is never wrong in a test.

The second half of a check's runs (16 of 32, `late_dealt`) begin with a
`runs late` step for each cron: whole seconds up to its interval, and
with 12 chances in 100 up to five minutes when that is longer. The first
half says nothing and is as it was. The seconds are drawn from a stream
of their own, begun from the run's without moving it, so a late run
sends what it sent before until a late cron changes what a request
meets. A run's quiet end waits for the latest cron. A test's own `runs
late` is not taken into a run's stories: the run says its own.

Counted, the measuring build (every mistake on a line, none shortened):

- **The twelve planted faults, 40 seeds: 447 lines before, 445 after.**
  36 seeds say the same, line for line. In the other four a late run
  met other rows: one line more in one seed, one less in three. Of the
  eighteen kinds of line sixteen are found as often; `cancel_order`'s
  `assert` 37 times for 38, `list_products`' 7 for 8. With the lateness
  drawn from the run's own stream, as first built, every late run's
  requests changed: 112 lines of 10 seeds for 114, the single faults up
  and down by one to four. That is why it has a stream of its own.
- **A fault only a late cron shows, in a project of two crons** (one
  holds what is asked for a minute, one ends the holds; `take` asserts
  that a hold still held is not over): found by 9 seeds of 10 with one
  written test and by 20 of 20 with two, by 0 of 10 before. It is kept
  with `end_holds runs 3s late`, fails again when run, and with the
  line taken out answers `over`. A test of
  `project_tests_check_random.zig` holds it.
- **The design's own case is not met: 0 seeds of 10**, where it said 8.
  The second booking application, with `assert(wait.state !== "offered"
  || ctx.now < wait.offer_until)` planted in `leave_wait`. An offer
  there lasts an hour, and an hour of its seven crons is 541 runs, more
  than the 500 one random run may have (`cron_runs_max`), so no run gets
  past an offer's end. With 1,500 allowed: 0 of 10 again, and 37% more
  processor time for one check (113 s to 155 s). So the 500 stays. A run
  reaches a time a row holds only by the `after`s its tests wrote; what
  would reach an offer's end is a step that stands at a time a row
  holds, which the design left out. Before: 0 of 10 as well.
- **The applications as they are: nothing**, 10 seeds each: the shop,
  and the second booking application. The first booking application has
  faults of its own that random requests found before (a constraint
  refuses `request_code` and `close_room`): 29 lines before, 30 after,
  the same kinds, none of them a cron's lateness.
- **Time: no difference that a busy machine shows** (the shop with the
  twelve faults, medians of 20 seeds: 10 s before, 11 s after). The same
  requests, and the same number of cron runs but for the quiet end,
  which waits at most one lateness longer.

### Two faults nothing was tuned on

Planted after the four steps were built, ten seeds each. A product edited
after its image failed (`update_product` asserts): 10. A second decline
of one order (`payment_declined` asserts): 6. The second needs a decline,
a retry among the one to three requests that follow the order, and the
pair's second ending to be a decline again, which is one pair in five:
about one such order in a check. A fault that stands on one pair of
endings of one worker is found by most checks, not by each.

## What the test of the inputs found

The shop's real server, 10,000 requests a run, ten seeds a bug. A bug
counts as reached when at least 8 of the 10 seeds reach it.

The first generator failed: of four old bugs it reached one. The second
was tuned on those four, frozen, and then tried on eight new bugs that
another agent had chosen and planted without showing them. The rule was
fixed beforehand: inputs stay inferred if they reach six of the eight.

| Generator | New bugs reached | Requests that commit |
|---|---|---|
| Inferred | 8 of 8 | 36% |
| Declared (66 lines for 25 actions) | 7 of 8 | 35% |
| The first one | 3 of 8 | 8% |

So inputs are inferred, and a developer declares nothing. What the first
version keeps, by what was lost without it:

- **Which table an id belongs to, learned from the database.** Without
  it one bug is never reached and half as many requests commit.
- **Runs of 200 requests**, each with its own choice of actions and
  weights. In one long run every bug is reached by 8 seeds or fewer.
- **Acting again on what was just touched**: much the same, but one bug took
  eight times as many requests without it.

What it also says:

- **The failure page noticed none of the eight.** Every one was a wrong
  answer that looked right. Without rules `check` would have passed all
  eight shops, so what finds such a bug is an `assert`
  or a constraint the developer wrote.
- The weakest was a transfer from a product to itself: 8 seeds of 10,
  the last after 9,741 requests. A short run can miss such a bug.

What it does not show:

- The recorded requests held a success for every action. An action nobody
  recorded has no body to start from; a poor recording was not tried, and
  the report must name such actions.
- One small shop, whose fields are named as its columns are.
- No bug that needs a worker to fail, a crash, or two requests at once.

## What the comparison with production found

`zig build test-production` (`src/sim_production.zig`, before
`test-project`'s own tests) sends one sequence to the example's real
server and to the simulated one, with the same handlers behind both, and
compares every response, every CALL and its answer, the log and the
whole database, byte for byte. Nothing differed: not in the committed
sequence, and not in the 10,000 requests the test of the inputs
recorded, in 50 runs of 200.

What `check` can take from it:

- `src/sim_project.zig` is a harness that names no shop: the simulated
  server with a project's own handlers on the pipes. Its cost is one
  trip through a pipe for each CALL.
- Two things are the driver's to give, or a run does not repeat: the
  clock, and the state of the server's random source. The clock twice for
  an operation that signs in or revokes: at its start, and again when it
  commits, which stamps the cookie and the cutoff.

What it does not show, because each step waits for the one before it to
be done:

- Two requests at once, and a worker that ends while another request
  runs. The simulation chooses that order; production's is the
  machine's, so there is nothing to compare it with byte for byte.
- A page kept open (live updates), a handler or a worker past its time,
  a request process that dies, and a server that stops with work left.
  The simulation's own tests cover these.
- That the server is right. Both sides run the same server and the same
  handlers, so a mistake in either is the same on both: finding those is
  what the developers' own asserts and constraints are for, once `check`
  makes them fire.

## Beside it

- **Written tests** come first, on the same simulated server and with the
  same steps: `../internal/decision-test-format.md` (the owner, 2026-12-26).
- **A refusal that says why** needs nothing new (the owner, 2026-12-26).
  A route returns null only for a request no page of the project sends.
  What a person typed is judged in the handle, by a function of the
  application's that returns a message for each field; the handle answers
  a status, and the render calls the function again and shows the
  messages. The example shop does so (`limits.ts`, `answer.ts`), and
  `docs/guide/where-a-rule-goes.md` shows it whole. In development, the
  answer to a request that every route turned away names the action and
  says so.
- **Forms that work without JavaScript** are not in MVP 2.0 (the owner,
  2026-12-26).
