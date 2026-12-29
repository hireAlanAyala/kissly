# Random requests that go further and let time pass

Designed and measured 2026-12-28. Accepted for stage 3 of `mvp-map.md`, before
experiment 3; not built. The gain is modest: read the numbers kept aside.

## In short

Today almost all of the 6,400 random requests are refused at the door, and time passes by minutes
only. Four changes to the generator fix the first and part of the second. The developer declares
nothing; there is no new word and no flag.

1. **People.** Send each request as someone the tests showed can send it; sign people in as tests do.
2. **Stand.** Move the clock to a moment a row holds (a second before, at it, a second after).
3. **Stay.** After a write, stay with the row just made for a few requests.
4. **Twist.** Most runs become short: one test, whole or cut, then twelve requests about its rows.

Measured: requests that write go from 3% to 15% on the booking app; the open gap `time-passes` is
found by 5 of 5 seeds instead of 0; planted mistakes found today by one seed in five are found by
four in five. The random part costs about twice the processor time (booking app: 22 s to 38 s).

It is not a cure. Of 16 planted mistakes it finds 5; today finds 4. The gain is that a mistake
within reach is found by most seeds and not by luck. What stays out of reach is named below.

## What the measurements say (today's generator, one seed per app, every request written down)

| App | Requests that wrote | Most common answers | Most writes on one row in a run |
|---|---|---|---|
| booking (kissly-booking-2) | 3.3% | not_owner 23%, signed_out 18%, not_staff 15%, wrong_code 11% | median 1 |
| studio-river | 4.3% | the same four | median 1 |
| the TypeScript shop (no sign-in) | 26.8% | ok, not_found | median 7 |

- The values are not the trouble; the sender is. On the booking app 205 requests wrote, 162 of them
  part of signing in. `book` answered `ok` 6 times in 6,400. On river 9 of 33 asserts never ran.
- A run passes 11 minutes at the median. Time passes only by a 2% chance of one of the tests' own
  waits, so "15 minutes after X" is met only if a test already waits that long at that place.
- The tests take most of `check`'s time (booking: about 30 of 38 s). The random part has room to grow.

## The recommendation, part by part

**People.** While the tests run, `check` notes for each action who sent it, whether they were signed
in and which answers they got, and the steps by which a test signs a person in. A random request is
sent by a person weighted by how many different answers they got from that action (15% by anybody,
so refusals stay covered). A person not signed in is signed in by those steps, under a fresh name.
Alone, this takes writes from 3% to 11%.

**Stand.** In some runs, up to 10% of the steps move the clock to a time found in the rows: a whole
number in a table that lies ahead of the clock, or such a number plus one of the tests' waits. Crons
run on the way, under a budget of their own. This finds `time-passes`: the app stores when the hold ends.

**Stay.** After a request writes, the run keeps to the row it made for 3-8 requests, half of them by
the person who wrote it. Without it the planted double refund is found by 2 of 5 seeds, with it by 4-5.
**Twist.** Each of the 8 processes runs 2 long runs as today and 20 short ones. A short run plays
one test (each in turn), whole or cut at a random step, then sends 12 requests that follow its rows.
A test is the one thing we have that reaches deep. Without twist the double refund falls to 1 of 5.

## What it found that today's does not

Planted mistakes: 8 in the booking app and 8 in river, each one noticed by an assert, a constraint
or a row check, each with a proof test. Another agent wrote them before any tuning. Half were shown
to me while tuning, half kept aside. Five seeds each; the numbers count seeds that found it.

| | today | recommended |
|---|---|---|
| gap `time-passes`, wrong app | 0 of 5 | 5 of 5 |
| gap `assert-reached`, wrong app | 5 of 5 | 5 of 5 |
| shown: booking, river (4 mistakes each) | 3 and 1 of 20 | 8 and 4 of 20 |
| aside: booking, river (river's never opened before the end) | 3 and 0 of 20 | 6 and 0 of 20 |
| right apps (booking, shop, both gaps' right versions) | nothing | nothing |

- Shown: 4 of 40 to 12. Aside: 3 of 40 to 6. The gain aside is under half the gain shown, so part
  of the shown gain is fitting. Trust the aside numbers. With five seeds they are small numbers.
- By mistake: three double-refund mistakes go from 1-2 seeds to 4; one time mistake (cancel after
  the start, nothing owed back) from 0 to 2. Eleven of the sixteen are found by neither.
- A failure still shortens to a readable test. From a real `check` the double refund came out as
  20 lines (sign in, book, charge paid, staff cancel, customer cancels) and `time-passes` as 8.
- Same seed, same run: two runs of 6,751 requests were the same, line by line.
- Cost of the random part (machine under load, so clock times are high): booking 22 s to 38 s of
  processor, 3.1 s to 6.6 s on the clock; shop 15 to 21 s, 2.0 to 4.4 s; river 23 to 46 s, 2.8 to
  10 s; small apps 1.8 to 3.5 s. Requests become 5,800-7,000 in 176 runs, not 6,400 in 32.

## Tried and dropped

Counted on the two shown booking mistakes within reach, of 10 seeds; all four parts give 8.

- **Begin a run at a time a row holds:** nothing more found.
- **Plain requests** (30-70% of requests with no value changed): writes rise from 11.5% to 15.4%,
  the mistakes stay at 8. More writes of the same kind is not more reach.
- **More short runs** (26, 1 long): 7. **Short runs that stand:** 8. **Each action once per person first:** 8.
- One part taken out: no people 4; no stay 5; no twist 5; no stand 8, but `time-passes` back to 0.

## What it still cannot find

- **A day or more.** Every cron runs at each of its times on the way: the booking app's 7 crons
  make about 9,400 runs a day, some 7 s a jump. Two planted mistakes need it. Kept rows matter
  here: a run that begins from a kept file begins at a time its rows hold, at no cost. Do that.
- **Values that must agree.** The right total for a booking, a code read with `let` and used after
  a wait, a second closure whose days overlap the first in one way. The generator copies values
  from tests and rows; it does not work one out. River's hour-long mistakes need such a request
  after the wait; I did not confirm that this alone is why they were missed.
- **Five to seven requests by three people with a cron between.** Three planted mistakes. Twist
  reaches them only if a test walks most of the path, and the planting removed those tests.
- **A wait inside signing in** (an old code let in): the sign-in steps are replayed as one piece.

## How it is built and tested

All of it is in the generator and what it learns from tests; nothing in the server, the test format
or the CLI. `prototype.patch` beside this file is the reference (690 lines with the measuring code, marked not for merging).

- Each new number is a limit with its reason beside it: 12 sign-in steps, 24 times, 1,500 cron runs
  for standing, 12 requests after a test.
- Tests: unit tests of each part beside the generator's; the same seed twice gives the same
  requests; `gaps/time-passes` moves to `gaps/sorted`, its wrong app the test that standing works;
  the right apps find nothing. Then break each part on purpose and see its test fail.
- To mend on the way: the summary line still says "32 runs"; the shortener leaves two waits in a
  row (`after 299s`, `after 5m`); the guide says 6,400 and 32.

## Order and size

People and sign-in first (about 250 lines): the rest needs requests to get past the door. Then stand
(150, closes `time-passes`), twist (100), stay (60). Each lands with its tests and passes the gates alone. After these, the most to gain is far times
from kept rows, then values that must agree; each needs a design of its own.
