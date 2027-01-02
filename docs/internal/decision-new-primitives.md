# When a new primitive is worth adding

Owner, 2026-12-28: "If we get more primitives suggested, make sure it's much
better than any existing primitive could do, and leads to more correct."

A primitive here is anything a developer learns by name: a word of the test
language, a call in a handler or on a page, an annotation, a command, a flag.

**A new one is proposed only when both hold:**

1. **What exists cannot do it, or does it much worse.** The proposal shows the
   best version written with what is there, beside the new one. A little
   shorter is not much better.
2. **Applications become more correct by it.** The proposal names a mistake
   that reached an application, and shows that the new primitive prevents,
   stops, finds or says it, where the version with what exists did not.

When only one holds, it is written down with the case that asked for it, and
waits for an experiment to ask again. Convenience alone is never enough: each
word costs every reader, every adapter and every page of the guide.

It is then shown to the owner before it is built, as all syntax is.

## Judged by it

| Suggested | Verdict |
|---|---|
| A test makes a cron late, `runs 20s late` | Built. Nothing could put one cron behind another, and a mistake that needs it was in an application |
| Tests open a page and click | Built. A page's script ran in no test; a price was sent in pence for pounds |
| Delete a stored file | Passes the first: nothing can. To be proposed before files are kept for good |
| `ends returned`, for a worker that names no action | No longer needed: since 2027-01-01 every run names an action, and a test says that action's name (`decision-worker-api.md`, section 6) |
| What a press sent, choosing a file, checkboxes, Enter, a stale page, in page tests | Wait, with their cases in `docs/plans/page-tests.md` |
| Steps a developer defines in code | No. A step whose meaning is code can be wrong itself, and `check` cannot send, shorten or read what it does not know |
| What touches what, on the command line (`kissly touches`) | No (owner, 2026-12-31). `grep` alone found all eight mistakes of its trial (`decision-rejected-checks.md`) |
| `reads` lines in `audit.txt` | Built, as **an exception** (owner, 2026-12-31). It passes the first: who reads a column through `SELECT *`, a view or a foreign key, no search for its name shows. It does not pass the second: nobody could name a mistake they would have stopped. Made because the code map needs them, and because they are the missing half of `writes`. No reason for the next one to skip the second |
| Data that a status carries from `handle` to its page (`facts`) | Waits (owner, 2026-12-31). A shared function does it, and no page was found that showed something wrong. The shape is in `decision-escape-hatches.md` |
| `// input`: lines that say what data an action takes | No (owner, 2026-12-29). Below |
| An action that runs because a row is ready | No (2026-12-29). Below |
| A list of test steps that makes its own ids | No (2026-12-29). Below |
| A page's saves sent one at a time, in order | No (owner, 2026-12-27): `decision-order-and-repeats.md` |
| Anything a phase puts on `ctx` for a later one | No (owner, 2026-12-31). Nobody could list what is in it |

Words of the test format are held to one rule more: `decision-test-format.md`.

## `// input`: what data an action takes

```
// input name: text 1..60
// input capacity: 1..100 | null
// input meal: meat | fish | plants
```

Lines under an action's route, read by the build. A wrong shape would have been
refused before the application's code; `check` would have sent each edge and
just past it; the build would have refused a page that sends an unknown field. It
was designed whole and read by both advisers, and **the owner dropped it**,
2026-12-29: "I think the validator doesn't fit cleanly into our syntax and
responsibilities and even if we build it, it won't have moved the needle on
stress testing the user space any more than just brute fuzzing." And: "It made
me uncomfortable trying to encode them in a comment DSL."

**Why:**

1. **It is a schema language inside comments.** Our comment lines name plain
   facts about an action: its address, how often it runs. These have kinds,
   ranges, choices and "may be null", with lists, objects, days and files still
   to come, and no editor or type checker understands any of it.
2. **What is valid is the application's business.** The framework would refuse
   shapes and the handler limits, so each limit would stand in two places.
3. **It would not have found the mistakes we make.** Of 49 real ones, almost
   none. Random requests with worked-out inputs found 8 of 8 planted faults,
   and with declared ones 7. What holds random requests back is who sends them
   and in which state, not the values.
4. **It passed the second half of the bar "weakly"**, in the words of its own
   design. One unchecked input is known to have reached a visitor (a time of
   `1e16` in an address showed the failure page), and nothing was saved wrong.

**What we give up:** a page that sends a field its action does not take is not
seen by the build, and shape checks stay written by hand, about 100 lines in
the booking application, most in shared helpers.

**In its place:** plain code that checks and answers with a status, an `assert`
for what must be true, the table's `CHECK`, and random requests.

Turned down on the way: reading the checks out of `route`'s code (most stand in
shared helpers, so the build would guess); the language's own types (one for
each language, and it needs a type checker); a file of its own (away from the
action it guards); kinds for e-mail and patterns (nobody agrees what an e-mail
is); comparing a limit with a column's `CHECK` in the build (only a shared name
ties the two). The advisers never agreed whether the server should refuse a
value outside the limits before the handler runs.

Checking a body of 7 fields took 269 ns in a bench and one of 20 order lines
2.1 µs, where a create takes about 19 µs. It was never measured in the server.

**What would open it again**, seen in real applications and not supposed: wrong
or missing input checks become a common cause of real mistakes; random requests
are shown to miss faults because they do not know the limits; or developers who
are not us ask for it, having written the checks by hand. **Then do not begin
from comment lines.** Ask first whether it can be ordinary code that the tools
learn from by running it, and begin with what the tools need: refusing the
request was the dearest part and the least needed.

## An action that runs because a row is ready

A developer would say which rows are ready and what happens to one, and the
framework would watch, loop and pace, in place of a cron that wakes, looks and
takes a few. **Not built** (2026-12-29): it takes away the easy part of a cron and
leaves the hard part, the query.

Tried on paper on three crons of the booking application, with the shop's and a
recipe's beside them; nothing was run.

| The same three crons | New words | Lines | Known mistakes it stops |
|---|---|---|---|
| Today | 0 | 136 | |
| Today, one row a run | 0 | about 123 | one, by advice |
| A cron that says `again` while rows are left | 1 | about 125 | none |
| An action for a ready row | 3 | 127 | one |
| A timer for each row | 2 | fewer | none, and it makes "the row keeps only now" likelier |

- All but one of the known mistakes in these files are in the query, which stays
  letter for letter.
- The name promises what it cannot do: of eight such queries seven are ready
  because time passed, not because of a save. Under it would be a cron whose
  pace nobody sees.
- A row that stays ready runs for ever, and needs a rule of its own to stop.
- Two ways to do one thing: each time a developer asks whether it is a cron.
- Splitting the cron that frees a room and offers it on breaks one case of "who
  asked first comes first".

The guide says what to do instead (`../guide/cron.md`, "A few rows each run").
**`again` waits**: it is built if a cron every second or two costs too much (each
run is a save; not measured), or if an application has a queue of thousands of
rows. The trial had no sum every night and no long queue.

## A list of test steps that makes its own ids

A list (`tests/*.steps`) is refused when it uses a `$name` that neither its line
nor a `let` of its own gives. Proposed: such a name is a new id for that one play,
so that a test need not name an id it never uses. Three of eight agents had to.
**Not built** (2026-12-29): **a forgotten value would become an id without a
word.** Leave out `email`, and Ann asks for a code with an id as her address; the
failure shows inside the list and not at the line with the mistake. Where any
text will do, the test passes on data nobody meant. The refusal finds each of
these before anything runs, for one word on a line.

What the agents lacked was the list, not the shorter line: five of the eight
wrote the sign-in out each time. The guide now points to lists where it speaks of
signing in. **If they still write it out**, the better change is that a list says
which ids are its own: a word of the test language, so the owner's.
