# Kissly's own gaps

**Every fault in an experiment that was ours to prevent or to show, kept
as a case that runs until a tool of ours finds it, and tried again from
then on.** How a fault is sorted: `../internal/decision-grading-tools.md`.
How a round that finds, sorts and closes them is run:
`../internal/gap-loop.md`.

Two numbers say whether we move: how many lines below are open, and the
share of an agent's effort that goes to Kissly (23.2% and 20.9% in the first
building of the booking application, 16.3% and 14.7% in the second, two
readers each).

Each line has a case in `gaps/`: a small application, right and wrong, and
what our tools must say of the two. One command tries them all, in two or
three minutes:

```
bash src/scripts/gaps.sh
```

It fails when a closed gap is missed again, and when an open one is found:
the line is then closed here and in the case, in the commit that made the
tool find it. It also fails when a line here and its case say another state.

| Gap | Seen in | What it let through | Job | State | Case |
|---|---|---|---|---|---|
| A test could not see what a worker is given | first building | four hours for the price of one | finds | closed: `given` in a test | `gaps/worker-told` |
| A page's script runs in no test | second building, and an attack | pounds sent for pence; a cancel button that never works | finds | closed: a test opens the page, types in it and presses its button (`opens`, `types`, `clicks`) | `gaps/page-script` |
| `audit.txt` says "tested" of a rule tested one way only | second building | half refunds that no test saw | says | closed: `NOT TOLD APART` names the columns that held one number in every test; the list says `reached by`, and `, once` | `gaps/tested-one-way` |
| A test must end at a second counted by hand | every mending | nothing; it cost the most repeated edits | finds | closed: a worker the clock asked for may run at a test's end, and is listed as `left running` | `gaps/test-ending` |
| Random requests go little further than the tests showed them | second building, tests taken away | none of 16 planted faults found; an `assert` a fault made false was reached in none of 4 cases | finds | open, no design. Worker endings, new, found 1 of 5 where the older tool found none. No small case is missed: see `gap.txt` of the line below; its case is an application of that width | none yet |
| The same, in a small application: a rule written as an `assert`, broken after five requests by one person | made for the line above | nothing: it is found | finds, what an `assert` stops | closed: found by the requests `check` makes up | `gaps/assert-reached` |
| A test cannot lose a worker without its end | both buildings | work that is never asked for again | finds | open: waits for workers kept as rows, which take the state away. Until then the guide says that the age which counts as lost must be longer than the worker's timeout (fault 95 of the second building) | `gaps/lost-worker` |
| A test cannot stand at a second between two runs of a cron | both buildings | an offer taken at the moment it ends | finds | closed: a step makes a cron late, `end_overdue runs 20s late`. Each of the four faults (14 of the first building; 15, 109, 110 of the second) fails a test that passes on the right application, and that fails on both without the line | `gaps/cron-second` |
| A test could not begin from rows made before a rule changed | second building (river 02) | old bookings given the new terms while 134 tests passed | finds | closed: a test begins `from kept/NNNN_name.sql`, rows as that migration left them, which the later migrations then meet; `check --keep` writes the file | `gaps/old-rows` |
| A worker's own code runs in no test | both buildings | a lost answer taken for a no | finds | open; put off by the owner: a worker is kept small and decides nothing (`../internal/decision-workers-carry.md`) | `gaps/worker-code` |
| The requests `check` makes up never let time pass | third attack | the failure page for a cancel after the end: an `assert` that 6,400 requests never reached | finds, what an `assert` stops | open, no design. The late crons were tried on it: missed still. They find an action that trusts a late cron where the time is in reach (a hold of a minute: 20 seeds of 20, none before), and not at the end of an hour's hold in an application with many crons: an `assert` planted in the second building's `leave_wait`, that a wait still offered is not past its offer's end, is found by 0 seeds of 10. An hour of its seven crons is 541 runs and one random run may have 500; with 1,500, 0 of 10 again and 37% more processor time. The idea left: a random step that stands at a time a row holds | `gaps/time-passes` |
| What a person typed is written into a page as markup | both buildings | a room's name shown as markup | prevents | open; put off by the owner (escaping, `roadmap.md`, "Parked by the owner"); ours, as it is true of every application | `gaps/markup` |

**Job** is which of the four jobs the tool behind the line does or is to do
(`../internal/decision-grading-tools.md`, "Four jobs"): prevents, stops,
says, finds. Only a tool that finds is held to faults found. For one that
prevents or stops, the case takes it away or breaks what it guards, and
something must go wrong; for one that says, the case asks what it says.

An open line says who mends it, or the owner's word that puts it off. A
line that has neither for two rounds stops the next round
(`../internal/gap-loop.md`, "When to start one").

## The rounds so far

Each fault that got through, with whose it is and the proof, is one line
in `gaps/sorted/`.

| Round | Planted | Got through | The developer's | Ours | No fault | Readers |
|---|---|---|---|---|---|---|
| First building of the booking application | 88 | 25 | 17 | 6 | 2 | one, read again by a second from the records |
| Second building | 116 | 36 | 22 | 12 | 2 | two; the second ran the 21 tests on the application and 5 on their faults |
| Three attacks on the second, as its people | | 10, 10 and 9 complaints | all but what follows | seen in them: `page-script`, `test-ending`, `time-passes` | | one |

A reader of the records marks two of the developer's as ours in part: 38
(`tested-one-way`) and, by the edge, 86 (`markup`).

Of the 80 planted faults of the second building that were caught, 76 broke a
rule the developer had tested; 4 were shown by us alone or first. The two
sides are never added.
