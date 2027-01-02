# The loop an agent works in: build, attack, mend

The owner, 2027-01-01: "a testing agent that understands what kind of problems aren't easily
caught by other means (fuzzing, asserting, etc.) and specifically targets those problems", "this
is for the agent loop or guarantees provide to agents", and "stage these on a plan". Designed that
night and reviewed as TigerBeetle would (the design folder, `testing-agent/`).

**What the records say.** Four attacks on one application found 10, 10, 9 and 6 faults. Those the
building had left fell: 10, 7, 3, 0. Those a mending made rose: 0, 3, 6, 6. So the mending is the
weak half, and it is tried first. It is one application and one chain of attacks.

## The stages

The detail of each, the briefs word for word, and every line that changes in the guide are in the
design folder (`testing-agent/DESIGN-2.md`). Each stage may end the plan. The
numbers are names: the order they are run in is below them. Prices are output tokens.

- [ ] **1. Say what is guaranteed, and mend what the guide says now.** No trial. A table for the
  guide: what Kissly guarantees to an agent (a save is whole, two changes never overwrite each
  other, a call can be given again), what is a fact about one run, and what is never promised (that
  the rules are right; that an attack which found nothing means no faults). Three attacks at most,
  as `decision-grading-tools.md` has it; `level-serious.md` and the templates say five. A find's
  test must fail on the commit before its mend and pass after. Goes with the next change of the
  templates.
- [ ] **2. Try the mending** (about 650,000). The third attack's nine complaints, mended the new way
  three times and the guide's way once, each attacked once. The new way: the rule is written first,
  as little code as possible is changed, and a new agent attacks that change alone. It wins with
  fewer than 3 faults made in two runs of three; 5 are on record for today's way.
- [ ] **3. The table of states before building.** For each thing that holds money or a promise: its
  states, what can happen in each, and what the person is then owed and told. An empty cell is a
  rule nobody wrote. On paper it shows 7 of the 18 faults that no tool showed, and it failed once
  in a real mending. Tried in the building of stage 5.
- [ ] **4. A machine holds the rule once it is written** (about 150,000, a guess). At the commit
  before each mending the missing rule is stated as an `assert` or an `expect`, and the tests are
  run. The review expects 11 of the 18 to speak. With seven or more, `tests/always.test` is next.
- [ ] **5. The attacker's new brief** (about 650,000, and the building). It looks where nothing else
  holds. Tried beside today's brief on an application that is not about booking. Shipped if it is
  not worse; called better only if it is.
- [ ] **6. Who does what.** The owner: "some of the agents specializers might be overloaded or doing
  too much. Might be good to break them up but I'm not sure." Gone through agent by agent: one job
  was in the wrong place. The attacker finds and proves; what holds a find from then on is said by
  the one who mends it and knows the cause. One job was done by nobody: attacking a mending alone
  (stage 2). No other split has a record behind it, and each costs another reading of the project,
  72,000 to 94,000 tokens. Whether writing proofs cuts a hunt short can be read from the seven
  attacks we kept (about 50,000 to read), with no run.

**Ruled by the owner, 2027-01-01** ("Yes writes these on the plan as suggested"):

- The trials are run after Wednesday 6 January, 1 PM, when the weekly limit starts again. Order:
  stage 4, then stage 2. Stage 5 only if those two show something.
- What the third attack finds is told to the person, and mended only when they say so, for nobody
  is left to attack that mend. It goes in the guide with stage 1.

## What this replaces

- The comparison of 1.5 million tokens first designed for the attacker's brief. Stage 2 comes
  first, and stage 5 is smaller.
- The open items of `specialist-agents.md` wait for stage 6. Its trials and their numbers stay.
