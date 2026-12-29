# One main agent, and specialists that know one part

The owner, 2026-12-28: the project's `AGENTS.md` shows what the main agent
has to know and what can be left to specialists, "we should go this
direction". Not proved yet; the comparison below decides what is shipped.

## The split

| Agent | Has to know | Does not read |
|---|---|---|
| Main | the request, `RULES.md`, how an action is written, how one test is run | workers, page code, `replay`, `audit.txt` in depth |
| Correctness | tests, `check`, `replay`, `audit.txt`, asserts | page layout, deployment |
| Page | the thin client, what is shown after a save | tables, workers |
| Worker and cron | outside calls, asking again, work that is owed | page code |
| Debugger | the failure record, `replay`, a call written out and edited, the logs | the feature's request, the page's layout |
| Attacker | the rules, the running application, how a proof is written | how it was built, and why |

Two reasons. An agent pays for each page it reads: the two that built the
booking application took in over 100,000 tokens of the guide each. And who
wrote a rule is badly placed to doubt it: in one trial six rules were broken
together and all 127 tests still passed.

## What holds whoever does the work

- **The main agent writes one quick test for each rule**, as it writes the
  rule. That takes seconds, and waiting for another agent would not.
- **`RULES.md` is what is handed over.** The specialist tests what is written
  there. What the main agent knew and did not write cannot be tested, and
  the specialist asks instead of choosing.
- **The correctness agent changes tests and nothing else.** A failing test is
  its finding; the main agent mends the code.
- **A change of a few lines calls nobody.**

## The debugger

The owner, 2026-12-28: "we might also want a debugger agent in the md,
especially once we have the repl command and some other cli tools".

It is given a reference, or what a person saw, and nothing else. It gives
back the cause (file, line, the rows and the time that made it happen), a test
that fails because of it, and which rule is broken or missing. It changes no
code: who mends it needs the cause, not the search.

- **When it is called.** The main agent replays a failure once itself. If
  that does not explain it, it calls the debugger, so that dead ends do not
  fill the context of the agent that has to go on building.
- **It has work after the build is over**: a failure on a real site, with the
  record copied from there. No other agent here does.
- **It can be tried today**: `failures`, `replay`, and `replay` of a call
  written out as text and edited. The REPL gives it one more: ask the rows a
  question, and run one action by hand (`repl-and-status.md`).
- **How it is tried:** failures planted in the booking application, given by
  their reference alone. Counted: causes named rightly, tokens and minutes,
  against the main agent doing it with the same tools.

## What to build, in order

- [x] The correctness agent's brief: about 350 words. Tried once on the
  finished booking application, 2026-12-28 ("The first trial", below).
- [x] **The comparison, once** (2026-12-28; "The comparison", below): it did
  not win clearly. Not made standard.
- [ ] The comparison again, two or three times for both ways, as one run says
  little. The owner stopped further runs for that week; how to do it is written
  beside the experiment (`RERUN.md`).
- [ ] If it wins: its brief goes into each new project beside `AGENTS.md`,
  and steps 3 and 4 of `level-growing.md` shrink to what the main agent needs.
- [ ] The page agent and the worker agent as builders, each only after the
  one before it has won. Today they read and report.
- [ ] The debugger's brief, tried with today's tools, and again with the REPL.
- [ ] The guide's sections follow the agents: one section for each. The
  sections in `mvp-2.md` nearly do.

## The first trial

The correctness agent was given the finished booking application, its 74
rules and its 127 tests, and nothing about what we wanted to know. That
application had been through several rounds of attack and mending.

- **It found three rules the application breaks**, and a test fails for
  each. We read the code and the rules ourselves: all three are real. Somebody
  who never heard of an offer is refused the waiting list as if they had
  let it go; when five payments have no answer, one waits a minute longer than
  the rule says; staff are told to ring a customer one try too early.
- **Six rules we had broken beforehand**, unknown to it: its 45 tests notice
  all six, each with the test of that rule. The old tests notice none.
- **278 breaks of its own**, one at a time. Of the 228 for which the old tests
  were run in full, those missed 69, and it closed 57 of these. The 228
  lean towards booking, charging and the waiting list.
- **Cost:** 171,000 tokens and just under two hours, 85 minutes of them
  playing broken copies. Beside a change of one rule that is far too much:
  the comparison has to hold it to the rules the change touches.

What it does not show: that the main agent, given the same time and told to
do the same, would do worse. The comparison is for that.

## The comparison

Two requests of experiment 1b, given again from the same commit. One run of
each way.

| | Alone | With the correctness agent |
|---|---|---|
| Cancelling (a rule changed): faults the checking agent found | 2 small | none |
| Its tests | one real gap: the terms of old bookings | that gap closed, two tests a little weaker |
| Output tokens | 106,304 | 147,124 (+38%) |
| Adding time (a large new feature): faults found | 3 | 4, one of them in what worked before |
| Output tokens | 360,662 | 379,118 (+5%) |

No hidden test showed a fault in either way.

- **It helped where a rule changed** and old rows keep the old one. It tried 42
  breaks of its own; the tests noticed each.
- **It did not help with the large feature.** What was left there were chains
  of rare events that no rule spoke of: a room closed and opened again, a mail
  that did not arrive, a card answered late. An agent that tests the rules
  that are written cannot test one that is not.
- **What we do:** the main agent keeps the tests, and breaks each rule it
  touched once (`level-growing.md`). The brief stays for a change to a rule that
  existing rows were made under.

## What decides

Counted for both ways: sealed tests that fail; faults planted in the rules
that no test notices; faults an attacker finds; tokens of the main agent and
of all agents; minutes.

It wins when fewer planted faults go unnoticed, no more sealed tests fail,
and the main agent spends fewer tokens. If all agents together cost more, that
is written beside it, and the owner decides whether it is worth it. If only
the tokens move, it is a way to save money and is not called correctness.

Another framework can have specialists too. Whether Kissly's parts suit them
better is a separate question, with the Next.js comparison (`mvp-2.md`,
"Prove, or drop").
