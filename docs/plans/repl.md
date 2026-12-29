# `repl`: a session that stays open and remembers

**Paused after its first part (owner, 2026-12-29):
`../internal/decision-repl-paused.md`.**

A design, 2026-12-29. Its first part is built (#196), and a trial with eight
agents found that it made no difference to them (`repl-trial.md`). The owner chose the session that stays
open over one action run once ("I want the big repl primitive"). Accepted by
the owner the same day: `back`, `more`, `save`, and the starts `repl empty` and
`repl <a test file>`. Two advisers have read a summary of it; what that changed
comes first. A session that begins from a copy of the development database was tried
apart: it works, with named refusals, and is the fifth part (`repl-dev.md`).
Several agents, an editor and a person drive it by scratch files
(`repl-scratch.md`, accepted), which changes the order below: scratch files and
playing again after an edit first, then `save`, and the prompt after them. The
word "session" below goes: nothing a developer reads says it.

## What the advisers changed

2026-12-29. These stand over the design below where the two differ.

Both agree the core is right: the steps are the only truth, and the test
runner's own player makes everything else.

### Changed

1. **A development copy and a recorded request are put off** (deliveries 5 and
   6). Both advisers. The copy must agree with the server's log, workers, files
   and cookies do not come along, and such a session often cannot be a test.
   Rows of a backup stay reachable through a test's own `from kept/...` line.
   Cost, said plainly: `repl` cannot at first try an action on the rows of the
   development database. `replay` still shows a recorded request.
2. **A new step runs on the world already open.** Only `back`, an edit and
   `save` play from the start.
3. **"As before" compares everything**: rows, status, writes, workers, page.
   The "before" is the last whole run, not the last broken edit.
4. **A step that differs when no code changed** stops the session, shows the
   difference and refuses `save`: it is a fault found.
5. **Steps after one that cannot be played are kept**, listed "not played",
   and tried at the next edit. The first changed step is pointed at.
6. **`save` has one rule, at the prompt and in a pipe**: it refuses until
   every required line was typed, and prints the missing ones to copy. The
   marks and the one "yes" are gone. (TigerBeetle's view. The other adviser
   would accept them once; both call accepting a list a rubber stamp.)
7. **A test that fails today can be saved.** If the replay differs from the
   session: refused. If only a typed expectation fails: saved, and it says so.
   (TigerBeetle's view. The other adviser would refuse; but a found fault is
   exactly what one wants to keep before mending it.)
8. **`save` never writes over a file that exists**, and names the steps whose
   writes nothing in the test reads.
9. **The shape of a worker's end is checked** as the server checks it.
10. **Limits**: steps in a session, runs of crons in one step, lines printed.

### Kept against advice

- `more`: one adviser would print everything up to a limit instead.
- Playing again after an edit stays third. One adviser would put it off; 15 of
  the 49 real mistakes were made by a mending.

### Rules against growth

- A session word is refused when editing the steps in a file and sending them
  again does the same (`list`, `edit 3`).
- A step word enters the test language first, because a test needs it.

### Order

1. Steps from a pipe or a test file, phases shown. The same steps through the
   session and through `check` must give the same record.
2. The prompt, `back`, `more`.
3. Played again after an edit.
4. `save`.

About 4,200 lines by the design's count; 5,500 to 6,000 with our usual overrun.

## The decision

**The session is a list of steps of the `.test` language, and nothing else.
Its database, clock and running workers are always "the start, then these
steps, played by `check`'s own player". Nothing is kept that the steps do not
make again.**

Everything that makes it more than a prompt follows from that one rule:

- **Going back** drops the last step and plays the rest again from the start.
- **An edit of the code** plays every step again on the new code and says
  which steps now answer otherwise.
- **Saving** writes the list as a `.test` file.
- **An agent** sends the list through a pipe. No prompt, an exit code.
- **A failing test** is opened at its end: `repl tests/hold.test`.

Playing again is cheap enough to be the only mechanism. Measured on the
booking application: a test of 37 steps takes 1.9 s from nothing, one of 9
steps 1.7 s. So about 1.7 s to begin and 10 ms a step.

**No step word is added to the language.** In a session, what is expected
under a step may be left out; the session then prints what came, in the
language's own form (`-> book ok`, `given {...}`), so a line can be read and
typed back. An `expect SELECT` with nothing under it prints its rows: that is
how rows are looked at.

**Three words belong to the session and never reach a file:** `back`, `more`,
`save`. A line is read as a step first; these are tried only when it is not
one. Leaving is the end of input.

**The start is always named**, because it decides which rows are there and
whether the session can become a test:

| Command | Begins from | Clock begins |
|---|---|---|
| `repl empty` | what the migrations make, as a test does; a first line `from kept/...` as in a test | 2026-01-01 00:00 UTC, or a first `at` |
| `repl tests/x.test` | that test's start, its steps played | as the test says |
| `repl dev` | a copy of the development database | the real time, read once and printed |
| `repl <reference>` | as `dev`, at the record's time, the recorded request as step 1 | the record's |

The clock stands still while a person types. Only `after`, `at` and
`ends timed out` move it; crons and worker timeouts that fall due then run, as
in `check`.

**No worker's code runs.** A worker's end is typed as the language has it. The
session refuses an end for a worker that was not asked, and prints what the
worker was told beside what is typed for it.

### One session: money that comes after the fifteen minutes

The booking application, with one mistake in `charge_paid`: it asks whether the
booking is still `held`, not whether the time is over. A cron writes `lapsed`
every 30 seconds, so for some seconds a late payment buys the room.

    $ kissly repl empty
    empty database, migrations 0001 to 0004. Nothing here is kept.
    00:00:00 > after 5s
    00:00:05 > ann plays sign_in {"email": "ann@example.com"}
        4 steps, ann is signed in
    00:00:05 > ann POST /bookings/$a {"room_id": "a000…0001", "day": "2026-01-05", "from_hour": 18, "hours": 1, "people": 2, "hour_cents": 1225, "card": "card-ok"}
        -> book ok
        prefetch  me      1 row   email ann@example.com
                  room    1 row   hour_cents 1225, capacity 4
                  mine    1 row   count 0
                  no row  same, closure, live, offers, next, waiting  (2 more)
        handle    ok
          saved   bookings  INSERT, 1 row
          asked   charge_card $a {"amount": 1225, "card": "card-ok", "key": "9c41…"}
        render    The time is yours for fifteen minutes. Your payment is being taken.
        running   charge_card $a, times out at 00:00:35
    00:00:05 > let key = SELECT charge_key FROM bookings
    00:00:05 > charge_card $a ends charge_refused {"key": "$key"}
        given {"amount": 1225, "card": "card-ok", "key": "$key"}
        -> ok
          saved   bookings  UPDATE, 1 row
    00:00:05 > after 885s
        end_overdue ran 29 times, 2 other crons: nothing saved
    00:14:50 > ann POST /bookings/$a/pay {"card": "card-ok"}
        -> pay_again ok
          asked   charge_card $a {"amount": 1225, "card": "card-ok", "key": "71be…"}
    00:14:50 > after 20s
        end_overdue ran once: nothing saved
    00:15:10 > charge_card $a ends charge_paid {"reference": "ch_a", "at": 1767225600000, "amount": 1225}
        given {"amount": 1225, "card": "card-ok", "key": "71be…"}
        -> ok
        prefetch  booking  1 row   state held, hold_until 00:15:05, charge asking, total_cents 1225, …
        handle    ok
          saved   money     INSERT, 1 row
                  bookings  UPDATE, 1 row
                  mails     INSERT, 1 row

The row says the time ended at 00:15:05, and it is 00:15:10. She says what is
right:

    00:15:10 >     -> returned
        no: it answered `ok`. Kept as what you expect.

She mends `charge_paid.ts` and presses Enter:

    00:15:10 >
    src/charge_paid.ts changed. The 8 steps played again:
      1 to 7  as before
      8       charge_card $a ends charge_paid …
              -> returned                       was: -> ok
              saved  refunds  INSERT, 1 row     new
              saved  mails    INSERT, 1 row     another row: `more 8`
              your `-> returned` holds now

Is a payment one second before the end still good? Two steps back, another way:

    00:15:10 > back 2
    00:14:50 > after 14s
    00:15:04 > charge_card $a ends charge_paid {"reference": "ch_a", "at": 1767225600000, "amount": 1225}
        given {"amount": 1225, "card": "card-ok", "key": "71be…"}
        -> ok
    00:15:04 > back 2
    00:14:50 > after 20s
    00:15:10 > charge_card $a ends charge_paid {"reference": "ch_a", "at": 1767225600000, "amount": 1225}
        -> returned
    00:15:10 > save tests/late_money.test
    The test, as it would be written. `?` marks what the code answered and you
    have not said is right:
        …
      ? ann POST /bookings/$a …          -> book ok
      ? charge_card $a ends charge_refused …   given {"amount": 1225, …}   -> ok
      ? ann POST /bookings/$a/pay …      -> pay_again ok
        charge_card $a ends charge_paid …      -> returned
      ? …                                      given {"amount": 1225, …}
    First line of the test, the rule in a sentence: money that comes after the fifteen minutes goes back
    Are the 5 marked lines right? (yes, or the number of one that is not) yes
    Played as `check` plays it: it passes. Written: tests/late_money.test

### The complaints

| Complaint | Answer |
|---|---|
| "You are rebuilding the test runner"; a second test language | It is the test runner: `check`'s parser and player, called a step at a time. No step word is new. The three session words cannot change the database and are refused in a file. **Conceded:** the session is new code of about a sixth of `check`'s size, and every later wish for a fourth word is where it would start to grow. |
| With no state the next action finds no row, and the wrong time | The state is kept, and the clock is the session's. |
| A worker's answer that could never happen | A worker never asked is refused. What it was told is printed beside the end. **Conceded:** the data of the end is what the developer believes the worker answers. Only the worker's own code can say otherwise (below). |
| Who is asking | Every step names who: a person, a worker's end, or the clock. |
| Three tools open a reference | One mechanism under all: `check`'s player gives a call to the handlers, and one printer shows it by phase. `replay` prints with the same printer and compares; the call as text is how rows are written by hand; `repl` is the only one with a database and a sequence. |
| A failure's data typed by hand is wrong | It is not typed: `ends threw`, and the server writes it. |
| "REPL" for something that exits | It stays open now. |
| A worker's own code against a slow or lost answer | Not here. The two meet in one place: `worker-code-tests.md` will write down how each worker really ends for each bad answer; a session could later say that a typed end is one that file has never seen. |

## Settled, each with what was rejected

**1. Words.** `back` (or `back 3`), `more` (the last step in full; `more 8`,
`more room`), `save <file>`. Rejected: `quit` (end of input does it); `rows`
or `show` (an `expect` with nothing under it); `steps` (`save` with no file
prints the list); `undo` of a chosen step, marks and branches (edit the saved
file and open it); `yes` to confirm a line (the review at `save`); a mark such
as `:save` (the owner's sketch has plain words, and "a step first" settles a
worker named `save`). Starts are arguments of the command, not words of the
prompt.

**2. The copy.** `empty` is the first delivery and the only start that is
always a test. `dev` copies the database once with SQLite's own copy, safe
while `dev` runs, keeps that copy untouched and plays on a second one.
Measured on 1 GB: 12 s for the first copy, 0.6 s for each one after. Proposed
limit 2 GiB, refused above it with the size. Not in a `dev` session, and said
at its start: workers that were running, uploaded files, and anyone's cookie
(people sign in again). Never the live site's: the command takes no path and
no address, only the project's own development database. Rejected: playing on
the development database itself; a default start.

**3. The clock.** As the table. Crons run when due; the first run of each is
one interval after the start, as in `check`. Rejected: a clock that follows
the wall (a slow typist would change the answers, and playing again would
not repeat).

**4. What is shown.** Under a step: the action and status as `->`; a line for
each prefetch name that has rows, the first row cut to the width; names with
no row together on one line; each save as its table, kind and count; each
worker asked, whole; the page's first line as a person reads it; workers now
running. For a step that moves the clock: only runs that saved or asked
something, the rest counted. Ids print by their `$name`. `more` gives every
row, each SQL with its values, the whole page. Rejected: a sentence about what
a save means ("held until 14:18"): the tool cannot know it.

**5. After an edit.** The session builds and plays again before the next line,
an empty line included. A step that cannot be played any more (its worker is
no longer asked) ends the session there; the later steps wait and are tried
at the next edit. A build that fails shows the build's error and plays
nothing. This is the best part for a person: 15 of the 49 real mistakes in the
booking applications were made by a mending, and here every step whose answer
moved is named after each save of a file.

**6. Saving.** Written: the steps, what the developer typed under them, and
the lines the language requires (`->`, `given`) as the code answered them,
each shown with `?` and accepted once before anything is written. Never
invented: `shows`, `hides`, rows. `save` then plays the file as `check` does,
from a test's start; if a step answers otherwise than in the session (a `dev`
session that leaned on a row no test has), it names the step and writes
nothing. From a pipe there is nobody to ask: `save` refuses while a required
line was not given in the input. Who decides what is right: the developer,
shown each line; no better than `check`'s "the line to add" today, except that
the rows were on the screen.

**7. An agent.** `kissly repl empty < steps`: the same text, no prompt, no
question. It stops at the first line that cannot be played. Exit 0: all
played and all that was expected held; 1: something expected did not hold, or
an action failed; 2: refused. An agent's session is its file, grown by a line
and sent again. One shot is one line.

**8. A reference.** The recorded request is step 1, as a person the session
signs in as the record's user, at the record's time, on a `dev` copy. Each
prefetch name says whether today's rows are the recorded ones. A worker's end
or a cron's run from `dev` is refused toward `replay <reference>`, which
shows it on its recorded rows with the same printer. Not checked: that a
record holds enough to write the step's method and path.

**9. Reuse and size.** As they are: `check_run.Play.open/step/close` and
`Runner` (clock, workers, names, people), `Driver.answer_given` (every call
and answer of a step), `call_text.call_decode` (rows by name),
`failures_command.answer_decode` and `answers_compare`, `check_kept` and
`migrate_kept`, `replay_command.HandlersProcess`, the printer of found tests.
Changed: `check_steps.Parser` (one step, `->` optional), `check_before`
(kept between steps), `check_run` (what is expected checked after the step,
by the same functions). Not used: `check_play`, `check_main.Suite`.

| Delivery, each landable alone | Lines, with tests |
|---|---|
| 1. Steps from a pipe or a `.test` file on `empty`, the phases printed, exit code | 2,000 |
| 2. The prompt, `more`, `back` | 900 |
| 3. Played again after an edit, what changed | 800 |
| 4. `save` | 500 |
| 5. `repl dev` | 700 |
| 6. `repl <reference>`; `replay` on the same printer | 700 |

About 5,600 lines; with our usual overrun, 7,000 to 8,000. `check` is 32,000.
Risks: the `dev` copy (the database must agree with its log, and that path is
not traced); a step that does not repeat would be reported as changed by an
edit that did not happen; expectations checked after a step must not become a
second comparer; a session holds at most `check`'s 1,000 steps; the prompt
has no line editing at first; Zig handlers send no call, so nothing is shown
between their phases.

**10. Against the bar, and what exists today.** A scratch `.test` file under
`check` already gives the sequence, the state, the clock, workers' ends and
every refusal, in 2 s a try. It does not show a row between phases, it wants
`->` and `given` before anything was seen, and it says nothing about what an
edit changed. Delivery 1 closes the first two, and for an agent that is
nearly all of it. The prompt, `back`, the change after an edit and `save` are
for a person at a terminal. The mistakes it speaks to: a service's late or
failed answer (11 of 49) and a mending that breaks something else (15 of 49).

## Delivery 1, as built

`kissly repl empty` and `kissly repl tests/<name>.test`, steps from a file
or a pipe (`src/repl.zig`, `repl_shown.zig`, `repl_command.zig`; the proof
in `project_tests_repl.zig`). Where it left the design above, and why:

- **The run's text is read whole, then played step by step.** The
  design read one step at a time. The test's file and standard input are
  one text, read by `check`'s whole-file path: its parser, `check_before`,
  the lists, `hides`, kept rows. Only then are the steps given to
  `Play.step` one at a time. So there is no second way to read a step, and
  a later delivery's prompt reads the text so far again. To stop at the
  first line that cannot be played, the text is cut before that step and
  read again; its refusal alone is printed.
- **A step with no `->` is a flag on the step** (`Step.answer`), not other
  types: its expected words are empty, and each check of them asks the
  flag. Only `repl`'s parser makes one; `check` asserts it meets none.
- **A failure goes on only when the step was played whole**
  (`Failure.step_whole`): the action ran, and only what was expected
  differs. Any other failure ends the run, as later steps stand on it.
- **Steps on a page are refused.** The program that runs a page's code is
  not started by `repl` yet.
- **A write is printed as the statement**, as `check`'s failures print
  it, from the server's log, under the word `write`. The design showed
  table, kind and row count: the log does not hold the counts, and a
  second reader of SQL is what this must not grow. The word is not
  `saved`: a statement that met no row is in the log too. What is known
  without touching the server's path is SQLite's count of rows changed on
  the connection, read before and after a step: when it did not move, the
  step says that no row changed. The framework's own rows (the marker of
  a worker's transaction, a revoked user, a packed file) are taken off
  the count: SQLite tells of each row changed with its table's name
  (`sqlite3_update_hook`, `Runner.rows_changed_watch`), and those of a
  `framework_` table are counted apart. A row SQLite does not tell of is
  not taken off, so the note is never said of a step that changed a row.
- **Each write is under the action whose log entry it is.** The step's own
  action's under `handle`; those of crons and failure actions under `ran`,
  with the action's name, counted apart. An action that failed shows none.
  A worker's end is shown the action of its own run (`Given.run`), and
  an action its own CALL's rows (matched by the seed, which is made from
  the operation's reference): two workers with one failure action may end
  in one step.
- **Lines of the test language are typed back and hold** (`->`, `given`):
  whole, hidden characters as `\u202e`, an id as its digits with the
  `$name` in a note. Rows an `expect` cannot hold are printed as `row`
  with the reason: over 64, several in no order, a blob, an infinite
  number, over 32 values, bytes that are no characters. No word or form
  was added to the language.
- **A wrong `given` goes on**: the end is played, and the failure is one
  of a step played whole (`check_run.Setup.repl`). In a test the end is
  not played, as before.
- **The end says what `check` still asks** when every step held: an end
  with no `given`, a worker that still runs (`Play.end_failures`, the
  checks `check` makes at a test's end, each of them said), and with them
  how many steps have no `->`. The exit code is the steps'.
- **A step that left less on record than it ran fails** (`unrecorded`,
  `check_run.zig`, for a test too): what a step did is read from the
  records, and a full disk drops them while the server runs on. A request
  with no `->` that no action took fails as one with a `->` does.
- **A pipe is read whole by the CLI before the lock** and handed on as a
  file with no name (`cli.zig`, `repl_input_take`). The CLI opens
  `/dev/null` on a standard descriptor that was closed
  (`descriptors_open`), for every command: the lock's file took its number.
- **The limits are `check`'s**: 1,000 steps and 800,000 runs in a step, so
  every test opens as `repl` and every run of it can be a test. Printing
  has its own: 80 lines under a step, 20,000 in `repl`, 160 columns.
- **Refused before a step**: the end of a worker that does not run, and an
  end whose data, with its names filled in, is over the server's limit.
  The size check is the player's (`Runner.end_data_over`), which fails a
  test's step with the same words. The server's other check of that data
  (JSON) is the parser's already.
- **Its data is in `framework/check/runs/repl`**, replaced by the next
  run, so that the `again:` line of a failure works.
- **One place says what `repl` begins from** (`Start`, `repl.zig`).

Not built, as ordered: the prompt, `back`, `more`, `save`, playing again
after an edit, `dev`, a reference.
