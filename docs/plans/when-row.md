# An action that runs because a row is ready: tried on paper, not to be built

2026-12-29. **Not to be built.** It takes away the easy part of a cron and leaves
the hard part as it was.

## The idea

A cron that ends unpaid holds wakes every ten seconds, looks for them, takes so
many and loops. The developer would say instead which rows are ready, and what
happens to one of them; the framework watches, loops and paces.

## What was tried

The three crons of the booking application were written again in the new form, from
versions that different agents had mended, with those of the example shop and of a
recipe. It was set beside cheaper rivals. Nothing was run.

| The three crons of one version | New words | Lines | Known mistakes it stops |
|---|---|---|---|
| Today | 0 | 136 | |
| Today, one row a run, by the guide's advice | 0 | about 123 | none by itself, one by advice |
| A cron that says `again` while rows are left | 1 | about 125 | none |
| An action for a ready row | 3 | 127 | one |
| A timer for each row | 2 | fewer | none, and "the row keeps only now" is likelier |

## Why not

- **The rules are in the query, and the query stays**, letter for letter: which hold
  is over, which mail is useless. All but one of the known mistakes in these files
  are there.
- **The name promises what it cannot do.** Of eight such queries, seven are ready
  because time passed, and not because of a save. Underneath it would be a cron
  whose pace nobody sees.
- **Two ways to do one thing**: each time, a developer asks whether it is a cron.
- **A row that stays ready** runs for ever, and has to be stopped by a new rule.
- Splitting the cron that frees a room and offers it on breaks one case of the
  rule that who asked first comes first.

## What to do instead

- [ ] In `../guide/cron.md`: one row a run, with a short `every`, where a run's
  writes change which rows are ready; one statement where the rows do not differ; a
  worker of its own for work that strangers can ask for. First measure what a cron of
  every second or two costs, since each run is a save.
- **`again` waits.** It is built if that costs too much, or if an application has a queue
  of thousands of rows.

## What the trial does not say

Two booking applications and eight crons, all written by one model. None has a
sum every night, or a long queue.

The design and the files written again are on the owner's machine:
`/mnt/ssd/precious/kissly-designs/when-row`.
