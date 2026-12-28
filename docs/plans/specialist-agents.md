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

## What to build, in order

- [ ] The correctness agent's brief: about 350 words, drafted. Tried once on
  the finished booking application before it is compared.
- [ ] **The comparison**, after the first four requests of experiment 1b,
  which run as designed. Two of them, a rule added and a rule changed, are
  done again from the same commit with the correctness agent. Twice each,
  for both ways, as one run says little.
- [ ] If it wins: its brief goes into each new project beside `AGENTS.md`,
  whose steps 3 and 4 shrink to what the main agent needs.
- [ ] The page agent and the worker agent as builders, each only after the
  one before it has won. Today they read and report.
- [ ] The guide's sections follow the agents: one section for each. The
  sections in `mvp-2.md` nearly do.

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
