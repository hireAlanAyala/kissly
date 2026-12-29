# A random crawl in `kissly check`: tried, and not to be built

2026-12-29. Planned on the owner's word ("put this in a plan but don't start
it"); the owner gave the word for the trial alone later that day. **The trial
says do not build.** Its result comes first; the plan below it is as it was
before the trial, and where the two differ the trial is right.

## The trial's result

The 16 planted mistakes, 5 seeds each, the same processor time for each arm. A
find is 2 seeds of 5. The bar and the 8 mistakes kept aside were fixed before
any result.

| | Random requests, as accepted (`random-requests.md`) | The same, most moves made on pages |
|---|---|---|
| Found, of the 8 kept aside | 1 | 0 |
| Found, of all 16 | 4 | 0 |
| Pairs of action and answer reached, a seed (two applications) | 147 and 178 | 98 and 108 |
| Moves in the same time (two applications) | 6,766 and 6,905 | 829 and 988 |
| Said of a right application | nothing | nothing |

The bar asked for two more finds than the random requests, or a tenth more
pairs. The crawl had fewer of both, and reached no pair the random requests
missed.

- **A page move is dear**: about five requests' time, where this plan
  computed 1.7. That gives one move for every eight.
- **Cost is not all of it.** On two of the mistakes the crawl was given as many
  moves, at over five times the time. It found one of the two, which the random
  requests find in more seeds.
- **Pages do not lead there.** A page offers what is allowed now. These
  mistakes need a rare meeting of people, workers and time, which a request
  sent directly reaches sooner. The three finds that were traced came
  from such a request, not from a button.
- **The two real mistakes in its reach**, an `assert` untrue after the end and
  the same closure twice, were in the planted set. Neither was found, by
  either arm.

**What the trial does not say.** Every planted mistake breaks a rule. None was
a fault of a page alone: a link to nowhere, a script that throws. A crawl
would see those, and so would a plain look at each page the tests are
answered, with no crawl ("Links and pages" in `mvp-2.md`). That smaller idea
stays. Choosing the next move more cleverly was not run: a better choice cannot
give back a factor of eight. Boxes to tick, radio buttons, files and the back
button were not in the prototype.

**What would reopen it**: an application whose faults lie in its pages and
not in its rules, or a page move that costs what a request does.

The full numbers are on the owner's machine
(`/mnt/ssd/replaceable/kissly-crawl-design/RESULTS.md`).

## The decision, before the trial

- **One engine.** The crawl is a new kind of move inside today's random runs,
  which already have people, workers' endings, the clock, shortening and
  found tests.
- **A move**: follow a link, fill a form and press its button, a worker ends,
  the clock moves, or a plain request (the attacker, one move in six).
- **A fault** is today's (a crash, a failed `assert`, a refused write, a
  limit) plus a page's script that throws and a link no route takes. **An
  offer the action refuses is a note, never a failure.**
- **No new word now.** What a `.test` cannot say is skipped and counted.
- **The trial comes first.** Build only if it passes it.

## What it would pay back, by the mistakes we have

Asked by the owner on 2026-12-29. By reading, before the trial. A line for each mistake is at the end of this page.

**Of the 49 real mistakes attackers found, at most 2 to 4 would stop a crawl. It pays
where a rule is already written as an `assert` and pages lead to breaking it.
It does not find the rules nobody wrote, and most real mistakes were those.**

| Cause of the 49 real mistakes | Count | The crawl |
|---|---|---|
| One fact kept in several places | 11 | at best 3 notes, of a page offering what is refused |
| An outside service is not a yes or a no | 11 | 0 |
| Trusted input | 6 | 2 perhaps, not checked |
| History lost | 5 | 1 likely (the same closure made twice) |
| Two right rules, wrong together | 5 | 0 |
| A limit got round by repeating | 4 | 0 |
| Time | 3 | 1 possible (an `assert` untrue after the end) |
| Kissly's own, and plain slips | 4 | 0 |

Notes are not in the 2 to 4: on right applications two of two were false alarms.

The 16 planted mistakes are the other half of the picture. Each breaks a rule
that an `assert` or a constraint already holds:

| Where the mistake lies | Count | Who could find it |
|---|---|---|
| On a path that pages offer | 7 | the crawl; the random requests miss all seven |
| On a page left open while time passes | 4 | the crawl perhaps, if such a page keeps its button |
| Only by a request no page offers | 3 | the random requests, today |
| Nobody gets there | 2 | neither |

So:

- **What limits it is the `assert`s, not the pressing.** Each rule written as
  an `assert` is one more thing a crawl can notice. In an application with few,
  it finds crashes, script errors and dead links, and none of the 49 was one.
- **It is not the answer to the two largest causes.** Several places: a test
  that presses what a page offers, and the search for copies. Outside services:
  the guide's page, and the workers' endings `check` already tries.
- **The price** is about 2,000 lines and, computed, 1.7 times today's time for
  the random runs.
- **The order stays**: planned, the trial first, and built only if the trial
  finds planted mistakes that the random requests do not.

How far to trust it: one kind of application, built twice; the 49 are what was
left after building, so mistakes a crawl would have caught during the building
are not in them; and reach was judged by a reader.

## 1. Moves

- **Links** are followed as `opens <address>`, so a link never needs a name.
- **Presses** only what a test can name: its words, with `in #id` when two
  say the same. Any other button is counted, not pressed.
- **Fill before the press**, never as a move of its own (Dynodroid's rule,
  read).
- **The page's script runs for every press**: in the booking application
  every button's handler builds the request (the price, a new id, the
  refund). HTML alone is enough only for links and GET forms.
- **A page with no form**: its links, or an address the run has seen.

| Field | Value |
|---|---|
| dropdown, radio | one of the choices; the empty one sometimes |
| checkbox | ticked or not |
| number | min, max, between, one past the edge |
| date | today, a day either side, dates that stand in the rows, the page's own value |
| text | short, at `maxlength`, odd characters (`<`, `{{`, a quote, non-Latin) |
| required | filled nine times in ten |
| no hints | what the label or `name` matches in a test's typed text or a request's field, then a value from the rows (a code, a search), then a word |

Signing in is by the steps the tests have (`ann plays sign_in`): a mailed code
cannot be guessed.

**Choosing.** Weighted random first; then, each only if the trial shows gain:

1. **Less-taken first** (Dynodroid's BiasedRandom, read: a count per offer
   and set of offers on the page; nothing starves). Its "20 times fewer
   events" is against a tool that sends events the screen ignores; we never
   do, so expect much less.
2. **Keep what reached something new** (as AFL; not read). A run already
   begins from a test; a kept run is the same thing.
3. **Swarm** (not read): each run its own weights, as runs already deal
   endings and late crons.

Not worth it: learning crawlers (WebExplor, abstract only read); the 2015
comparison (read) found plain random gave the highest coverage. Quickstrom
(read) picks uniformly among actions the user declares; only the user's
formula is a fault. Bombadil (manual read) picks by equal weights and, with
nothing written, fails on console errors, uncaught exceptions and HTTP 400
or above: our list, less the asserts.

## 2. An offer that is refused

A page just opened, a button pressed with only choices the page gave, nothing
between, and the action saves nothing though it can: said once per page,
button and status.

It cannot be a failure. On the finished booking application the earlier pass
(measured, 70 presses) said one, a right refusal. By reading, a second: the
page of a taken hour offers "Book and pay" on purpose. Two false alarms, no
true one.

## 3. With the random requests

Beside them, in the same runs. By reading the 16 planted mistakes: the three
that random requests find are presses **no page offers** (a second cancel, a
payment after cancelling); seven they miss lie on a path pages lay out. Not
measured.

## 4. People and tabs

- **Several people**: the runs' own, each with a page. **Double press**: the
  same step twice.
- **Comes back later**: an open page keeps its buttons while the clock moves.
- **Old tab, back button**: six of the booking application's pages are live
  and redraw after a write, so an old tab needs a page whose updates stopped.
  No step says that.

## 5. Cost (the page trial of 2026-12-26 and the generator's runs; not the crawl's)

- A random request: 3.4 ms of processor (6,400 in 22 s).
- Opening a page: 6 to 11 ms more. A press beyond its request: 0.3 ms.
  jsdom: 250 ms once a process.
- Computed: 6,000 moves, a third of them opens, 1.7 times today.

## 6. Short, and written out

Shortening is today's; a press's `->` lines are filled from what it sent.
**Missing from the language** (the words are the owner's):

1. tick or untick a box; 2. choose a radio button; 3. choose a file;
4. answer a `confirm()` box (the booking staff's cancel asks one, so that
   button cannot be pressed at all); 5. Enter in a field;
6. a page that is no longer updated; 7. a second tab of one person.

## 7. What it cannot find

A wrong word, sum or mail (nothing says it is wrong); a day or more away; a
rule nobody wrote; what needs 1 to 7 above.

Strictly, found: **0 of 49 and 0 of 16, because nothing ran.** By reading
(a line for each is at the end): of the 16, 7 lie on a path pages offer, 4 need
a page left open while time passes, 3 only the attacker reaches, 2 nobody. Of
the 49, two have an `assert` to hit, three would be notes, two were not
checked, 42 nothing.

## The earlier try that found nothing

"Every button pressed" (2026-12-28: 0 planted faults, 8.4 s) pressed each
button once, on pages the tests had reached, forms left empty (23 of 93 not
pressed), no worker ending, no time passing. Every planted mistake needs 2 to
7 moves, most a worker's ending, half some time. This plan differs in exactly
that. **Whether that is enough is not known**; the trial asks it.

## What the developer sees (shape; the names are made up)

```
failed: reopen_room: an `assert` in it did not hold
 --> framework/check/found/reopen_room_assert.test:10:23
   |
 4 | owner opens /staff/rooms
 5 |     -> show_studio ok
 6 | owner types "2026-01-07" in "Closed until" in #room-$room
 7 | owner clicks "Close" in #room-$room
 8 |     -> close_room ok
 9 | owner clicks "Open again" in #closure-$c
10 |     -> reopen_room ok
   |                    ^^ gave no status: an `assert` in it did not hold
   = keep: mv framework/check/found/reopen_room_assert.test tests/
```

## Step one: the trial

The stopped prototype and how to run it are on the owner's machine
(`/mnt/ssd/replaceable/kissly-crawl-design/proto/README.md`). The 16 mistakes, 5 seeds, the same processor time
for each arm:

- A: today. B: the accepted generator (people, stand, stay, twist).
- C: B with five moves in six on pages. D, E, F: C with less-taken, kept, swarm.

Counted: seeds that find each mistake, `action status` pairs reached, what is
said on the right applications.

**Do not build if** C finds, of the 8 kept aside, fewer than two more than B
(a find is 2 seeds of 5) and reaches under a tenth more pairs; or fails a
right application.

## Size and smallest delivery

About 2,000 lines: what a page offers 120, moves and values 750, written
steps and shortening 300, notes 150, tests and a fuzzer 700.

Smallest worth having: links and presses, forms filled from the control's own
HTML, in today's runs; today's faults, script errors, dead links. No notes,
no new word.

## Which mistakes the crawl would find: by reading, nothing was run

Strict count of found: 0 of 16 and 0 of 49, because the trial did not run.
Below is what reading the code and each mistake's proof says about reach.
"Path" means every step is a link or button a page offers.

### The 16 planted (each is noticed by an assert or a constraint already)

| Mistake | By reading | Why |
|---|---|---|
| booking 01 late money cancelled | attacker only | staff's page does not list a booking that ran out; random requests find it (4 of 5 seeds with the accepted generator) |
| booking 02 ticked days late | open page, time | "Arrived" is offered on the day only; needs the day's page left open two days. The page is live: unsure it keeps the button |
| booking 03 both cancel | attacker only | the customer's page is live and loses "Cancel" when staff cancel; also needs `confirm()` answered. Random requests find it |
| booking 04 close many days | path | 5 presses, 3 people, one cron; the closing form's dates must span the day |
| booking 05 offer past start | open page, time | "Accept and pay" pressed on a page opened before the start; the clock must stand in one hour |
| booking 06 nothing back | path | book for today, charge ends paid, clock to the start, "Cancel this booking" (the page sends 0 back itself) |
| booking 07 pay after cancel | attacker only | "Pay" goes when the booking is cancelled. Random requests find it (3 of 5) |
| booking 08 two offers | path | 6 presses, 3 people, two cron runs: long odds |
| river 01 old code | nobody | signing in is replayed as one piece, with no wait inside |
| river 02 settled again | nobody | needs a day or more to pass |
| river 03 closed inside | path | one person, three presses on one page, dates near each other: the likeliest |
| river 04 taken off then cancelled | path | 4 presses, two charges ended paid; staff's cancel may ask `confirm()` |
| river 05 added when over | open page, time | add time from a page opened before the end |
| river 06 closed after it ended | open page, time | cancel from a page opened before the end, after staff close the room |
| river 07 offer too small | path | staff edit the room smaller between a wait and its offer |
| river 08 third with an offer | path | 7 presses by 2 people, one cron: long odds |

Path 7, open page and time 4, attacker only 3, nobody 2.

### The 49 real

No fault of the crawl's speaks for 44 of them: the application did what its
code says, and no assert, constraint, script error or dead link is involved.

| Mistake | By reading |
|---|---|
| L2.2 the same closure twice, one opened | has an assert; a path of three presses on one page. Likely, not run |
| L3.9 an assert untrue after the end | has an assert; needs the clock past the end, then the press. Possible, not run |
| L1.9 "free, book it", then refused | a note at best (offer refused), and only if the words count as an offer: they are a message, not a fresh page. No |
| L2.6 "Ask to be told" to people who may not ask | a note, from a state the crawl must reach first |
| L2.8 "Try another card" after the fifth refusal | a note, after five charges ended refused on one booking |
| B room_cannot_be_closed, B staff_cannot_cancel | an id the page chose is another table's key: found only if the write is refused by a constraint. Not checked |
| B locked_out, L1.5, B not_the_bookings_shown, L1.4 (trusted input) | no: the attacker's kind, and nothing says the answer is wrong |
| B held_all_day_unpaid, B staff_pays_himself_back, L1.1, L1.2 (way round) | no: each step is allowed |
| L2.3, L2.4, L2.9, L2.10, L3.8, L4.4 (rules meet) | no: nothing says it is wrong |
| B cancel_mail_lost, B nothing_was_paid, B old_code_after_new, B refused_refund_never_final, B refused_refund_told_as_coming, L1.6, L1.7, L3.5, L3.6, L4.2 (outside service) | no: the endings are already tried; no assert knows the result is wrong |
| L1.3, L1.8, L2.1, L2.5, L2.7, L3.7, L4.3, L4.5 (several places) | no: a place that never held the rule fails nothing |
| L3.2, L3.3, L3.4, L4.1 (history lost) | no |
| B a_day_before_clock_change, L3.1 (time) | no: a wrong sum, and nobody pressing |
| B codes_stop_refunds, B mail_outage_stops_bookings (Kissly's own) | no: mended in the framework |
| L1.10, L4.6 (plain slip) | no: a wrong list and a wrong reason, both only words |

Two with an assert in reach, three as notes at best, two not checked, 42 no.
