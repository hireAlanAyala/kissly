# What else is missing: help that keeps an application right as it changes

2026-12-29. From the 49 real mistakes of the booking applications, the year of
changes, `our-gaps.md` and the five promises. Left out: everything on
`mvp-map.md` or in `ideas-kept-and-dropped.md`. No line
knows a business rule: each shows what the code does.

**Promise E has the least under it** ("change a rule years later, and see what
else moved": not proved). 15 of the last 25 mistakes were made by a mending,
and no tool spoke before the next attacker did. Lines 1 to 5 serve E.

| | Name | What it does | Real mistakes | Nearest today | New syntax | Size | Verdict |
|---|---|---|---|---|---|---|---|
| 1 | A state's values, place by place | For a column whose `CHECK` lists its values: the queries that name some values and not one that others name, and the action that changes it from fewer values than the rest | L3.7, L3.5, L1.7, "nothing was paid", the refused refund | `step` lines of `audit.txt` | none | medium | counted, and not built (`../internal/decision-rejected-checks.md`) |
| 2 | A worker in flight when its reason goes | `audit.txt` names each pair of a worker's ending and an action that writes the same row in between, and whether a written test reached it | L1.7, L3.5, L3.6, the older code's mail | worker endings and "late" in the random runs | none | small | worth designing |
| 3 | Sides no test reached | Which side of an `OR` in SQL, of a `?:` or an `if` in a handle, no test took | L4.5, L4.6 | `reached by`, `, once` | none | small in TypeScript, medium in SQL | worth designing, as the cheap half of Rule breaker |
| 4 | One id, one table | The build refuses an id that a page chose, or one row's id, used as the key of a second table | "room cannot be closed", "staff cannot cancel" | a sentence of the guide | none | small | worth designing |
| 5 | A test's earlier form, played on today's code | A test that was edited and whose committed form now fails is named: the rule changed, or the test was bent | year of changes, request 02: a test lost its case after the start, and the report said every break was noticed | `reach_lost` in `audit.txt` | none | medium | waits: one case |
| 6 | A list that came back full | `dev` and `check` say when a list has as many rows as its `LIMIT` | L1.10 | an `assert`, by the guide | none | small | waits: count the false alarms first, as `mvp-2.md` says |
| 7 | Rules over rows, `rules.sql` | Ruled already, and waits for a case | L2.1 is one: "no card is charged in a closed room", for the action written next year too | `assert` in each action | ruled | medium | waits; write the case into `check.md` |
| 8 | Two questions in the agent file | "What if nobody acts before the time is over?" and "what if it is undone, and done again?" | L3.1; L2.2, L3.2, L3.3, L3.4 | the guide's "how would somebody get round it?" | none | a paragraph | do it; it is no feature |

**Not ours:** the nine mistakes where two rules meet or a limit is got round.
The five where history was lost have line 8 only.

**Widen what is on the map, add nothing:**

- Rule breaker: line 3 is its part that breaks nothing, and could come first.
- The guide page owed for mail and cards: "sent" is not "in time" (L4.2, L3.6).
- Links and pages: the three page mistakes (L1.9, L2.6, L2.8) show only from
  a state in which the action refuses, never from a fresh page.

## 1. A state's values, place by place

Five of the sixteen "several places" mistakes are one shape: a column has more
values than one place thought. A mail can be `sending`, and three actions
dropped only `due` ones. A mending added the kind `opened`, and the staff's
list still named two. A refund can be `refused`, and the page's `else` called
it "on its way". The build knows the values, every query's comparisons, and
from which values each action changes a column. It can say "`show_day` names
`cancelled`, `closed`; four other queries name `opened` too". It never
refuses: many lists are short on purpose. Same reading of the SQL as
`../internal/decision-rejected-checks.md`.

## 2. A worker in flight when its reason goes

Four mistakes are one moment: a mail is on its way, an action takes its reason
away (the customer says no, the room opens, a newer code is asked for), and
the worker fails and is tried again. The random runs already make this happen,
and nothing says it is wrong, as no `assert` knows. What can be said is
whether a written test ever stood there. The pairs are few and come from the
code: "`send_mail` ends `mail_failed` after `leave_wait`: NOT REACHED". The
test is the developer's to write, and ours to name.

## 3. Sides no test reached

`audit.txt` says that a status was reached, and not by which way. Two mistakes
of the last attack sat on the side of an `OR` and of a `?:` that no test took,
while each status read as reached. For a handle the language's own coverage
gives the sides; for SQL each side of a top-level `OR` can be asked of the
rows a test left. The Rule breaker would name both, at half an hour a run.
This is the part of it that costs seconds, so it can be in every `check`.
