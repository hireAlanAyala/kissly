# A state's values, place by place: the decision

2026-12-29. The owner turned the build's refusal down before the counts were in: "the
build time idea seems risky. Too much implicitness in too messy of an area." The counts
agree.

## The decision

**Build nothing. Add one rule to the guide (about 20 lines) and widen one
sentence of the agent file.** No refusal by the build, no line in
`audit.txt`, no new syntax.

Three of the five mistakes were in a first build, with no value added.
Three are in SQL, where a short list is nearly always right.

## The counts

A throwaway script (`measure/`, patterns, not a parser) read both booking
applications at each mending and the shop at each schema change. A booking
application has 44 to 130 SQL statements and 21 to 39 handler functions that
compare a state column. A value was added five times: three in the second
application, two in the shop.

At the five additions together:

| What a tool could name | Places | Known mistakes |
|---|---|---|
| Each place on the column without the new value | 38 | 1 (L3.7) |
| Only lists of two or more values without it | 5 | 1 (L3.7) |
| No change needed: a write from fewer values than the others | 5 | 1 (L3.5, meant; its comment says so) |
| No change needed: every short list | 57 to 148 an application | the other 3, unseen among them |

- **A plain line in `audit.txt`** is the first row: 38 lines for one
  mistake. Not worth its noise.
- **The narrow line** (5 places, 1 mistake) is cheap, but rests on a guess:
  "a list of two was meant to be whole". It waits, with L3.7 as its case.

## The five, against plain code

One branch for each value, an end that fails, no `else` that decides.

| Mistake | Where | Caught? | A test stood there? |
|---|---|---|---|
| The refused refund | A `?:` in a render | **Yes**: five values, five lines of words | No |
| "Nothing was paid" | `state = 'taken'`; no row read as "nothing" | Doubtful | Yes, expecting the wrong words |
| L1.7 | Four `UPDATE`s from `due`, all alike | No: no branch | No |
| L3.5 | One `UPDATE` from `due`, ten from `due`, `sending` | No | No |
| L3.7 | `about IN (...)` in a page's query | No: the row is never read | No |

One for certain, one perhaps. Nothing reaches the SQL three.

## The rule

In the guide, `../guide/rules.md`, and in a new project's agent file.

## Rejected

- **A refusal by the build**, as for a render's statuses. A render must
  answer each status; a query picks rows, and leaves values out on purpose.
- **A refusal only when values change.** The same code passes or fails by a
  file's history.
- **Reading handler code.** At the five additions it named three places, all
  right.
