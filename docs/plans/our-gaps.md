# Kissly's own gaps

**Every fault in an experiment that was ours to prevent or to show, kept
until a tool of ours finds it, and tried again at each release.** How a fault
is sorted: `../internal/decision-grading-tools.md`.

Two numbers say whether we move: how many lines below are open, and the
share of an agent's effort that goes to Kissly (23.2% and 20.9% in the first
building of the booking application, 16.3% and 14.7% in the second, two
readers each).

| Gap | Seen in | What it let through | State |
|---|---|---|---|
| A test could not see what a worker is given | first building | four hours for the price of one | closed: `given` in a test |
| A page's script runs in no test | second building, and an attack | pounds sent for pence; a cancel button that never works | open: page tests, being built |
| `audit.txt` says "tested" of a rule tested one way only | second building | half refunds that no test saw | open, being mended |
| A test must end at a second counted by hand | every mending | nothing; it cost the most repeated edits | open, being mended |
| Random requests go little further than the tests showed them | second building, tests taken away | none of 16 planted faults found; an `assert` a fault made false was reached in none of 4 cases | open, no design. Worker endings, new, found 1 of 5 where the older tool found none |
| A test cannot lose a worker without its end | both buildings | work that is never asked for again | open: stage 3, crashes |
| A test cannot stand at a second between two runs of a cron | both buildings | an offer taken at the moment it ends | open, being mended: `end_overdue runs 20s late` (owner, 2026-12-28) |
| A worker's own code runs in no test | both buildings | a lost answer taken for a no | open; put off by the owner: a worker is kept small and decides nothing (`../internal/decision-workers-carry.md`) |

**To do:** keep the faults behind the lines as copies that can be run, the
right application beside the wrong one, so that a gap once closed is tried
again and not only believed. Today they are in the experiments' folders, not
in the repository.
