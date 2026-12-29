# Does `repl` help an agent? A trial of the first part

2026-12-29. **For an agent it made no difference**, neither in finding faults
nor in mending them. So the rest of `repl` (`repl-scratch.md`, about 4,300
lines) waits for a person to try the first part and want more. Asked of the
owner; not ruled yet.

Eight agents, none of which had used Kissly, worked on the studio's booking
application as it was first built. It has 19 known faults, each with a test
that fails. Half had `repl` and its guide page; the others' program and guide
did not name it.

## Finding faults

| | Proved | Of the 19 known | Plays of `repl` | Runs of `check`, about |
|---|---|---|---|---|
| With `repl` | 12 | 9 | 2 | 36 |
| With `repl` | 18 | 9 | 7 | 9 |
| Without | 15 | 10 | | 5 |
| Without | 21 | 11 | | 6 |

Every test was run again by us: each fails, but for two that are there to pass.
The count "of the 19" is one reader's. Each took 10 to 14 minutes.

## Mending seven complaints

The complaints were in a customer's words, with no cause. All four agents
mended all seven, in 20 minutes each. The seven were held to eight tests they
never saw: five passed in all four copies. The other three failed in all four, and by
reading them it is the test that is out of date (a hold that ends earlier, a
page that now sends which bookings and not how many, a refund that had already
left).

One of the two with `repl` never used it; the other ran four plays, and a test
found the cause of the one that mattered.

## Why

- **They read everything first.** Every one read the whole of `src/`, made a
  list of what looked wrong, and wrote tests. Nobody explored.
- **A failed test shows enough**: the page, the writes, the line. That is most
  of what `repl` shows.
- **`repl` was best past the end of a test**: what happens next, three hours
  later. That was used, by one.

Of eight, none wanted to run a plain function by itself. **All four that mended
wanted to run a worker's own code**, and each once a query on a few rows. The first is
`worker-code-tests.md`.

## What the trial does not say

- **Nothing of a person.** Somebody who does not hold the whole application in
  mind may well want to look inside. That is the owner to try.
- Two a side is few: only a large difference would have shown.
- An application of some 2,300 lines can be read whole. A large one cannot.
- The faults could all be shown with steps, which suits `repl`.

## What it found of ours

| What | Met by | State |
|---|---|---|
| A step may run 50,000 actions; two crons of 10 seconds pass that in under three days. **The four that mended changed the application's design to stay under it** | 8 of 8 | being mended |
| Signing in takes eight lines a person in every test; most of them wrote a script that writes tests | 6 of 8 | a proposal is being written |
| A worker's own code runs in no test: the new check each wrote there is proved by reading | 4 of 4 | designed; the part that needs no new words is begun (`worker-code-tests.md`) |
| A test that names a status the code does not have yet is refused, so it cannot be seen to fail before the mend | 4 of 4 | open; to break the rule afterwards is the way, and the guide says so |
| `hides` refused for a text no test shows | 5 of 8 | being looked into |
| A button that has only a label for screen readers cannot be named | 2 of 8 | being looked into |
| `check` stops with an overflow at a number near 2^53 in a test | 1 of 8 | being mended |
| `repl` prints a lot, and says the running workers after every step | 1 of 2 | open |

The files are on the owner's machine: `/mnt/ssd/replaceable/kissly-repl-trial`, and
`studio-1` to `studio-8` beside it.
