# The loop an agent works in: build, attack, mend

The owner, 2027-01-01: "a testing agent that understands what kind of problems aren't easily
caught by other means (fuzzing, asserting, etc.) and specifically targets those problems", "this
is for the agent loop or guarantees provide to agents", and "stage these on a plan". Designed that
night and reviewed as TigerBeetle would (the design folder, `testing-agent/`).

**What the records say.** Four attacks on one application found 10, 10, 9 and 6 faults. Those the
building had left fell: 10, 7, 3, 0. Those a mending made rose: 0, 3, 6, 6. So the mending is the
weak half, and it is tried first. It is one application and one chain of attacks.

## The stages

Each waits for the one before it, and each may end the plan.

- [ ] **1. Say what is guaranteed.** One short table for the guide: what Kissly guarantees to an
  agent (a save is whole, two changes never overwrite each other, a call can be given again), what
  is a fact about one run, and what is never promised (that the rules are right; that an attack
  which found nothing means no faults). Costs no trial. The guide and the decisions disagree on how
  many rounds there are, five or three: one answer.
- [ ] **2. Try the mending.** The same complaints mended today's way and the new way, several times
  each; what each broke is counted. The new way: the rule is written first, as little code as
  possible is changed, and a new agent attacks that change alone. If the new way breaks no less,
  it is dropped.
- [ ] **3. The table of states before building.** For each thing that holds money or a promise: its
  states, what can happen in each, and what the person is then owed. An empty cell is a rule nobody
  wrote. First on paper: which recorded faults would a cell have shown? Then in one new building.
- [ ] **4. A machine holds the rule once it is written.** Old commits are played again by random
  steps with the missing rule stated. The review expects 11 of the 18 faults that no tool showed
  to speak then. Waits for `kissly attack` ("Attack the App", `todo.md`).
- [ ] **5. The attacker's new brief.** It looks where nothing else holds, and hands back with each
  find the cheapest thing that holds it from then on. Tried beside today's brief on an application
  that is not about booking. Shipped if it is not worse; called better only if it is.
- [ ] **6. Who does what.** The owner: "some of the agents specializers might be overloaded or doing
  too much. Might be good to break them up but I'm not sure." An agent is split where two of its
  jobs spoil each other, and not because it is long: each split costs another reading of the
  project. What stages 2 and 5 show decides it.

OWNER: stages 2 to 5 cost tokens. Each says its price before it is run, and none is run before the
weekly limit starts again on Wednesday 6 January.

## What this replaces

- The comparison of 1.5 million tokens first designed for the attacker's brief. Stage 2 comes
  first, and stage 5 is smaller.
- The open items of `specialist-agents.md` wait for stage 6. Its trials and their numbers stay.
