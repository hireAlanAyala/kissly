# Correctness tools are built for the framework, then given to its users

The owner, 2026-12-25: "a moto for us is we build correctness tools for
the framework and then expose them to the user".

**A tool that finds bugs in the framework is not finished until an
application can use it, or it is written here why it cannot.** The
framework's own bugs prove the tool; then a developer gets it without
building it.

What makes this possible is already kept: a handler is given its time,
its randomness and its rows, so the same input gives the same answer
(`decision-handler-determinism.md`), and the build knows every
operation, status and table.

| The framework's tool | For an application |
|---|---|
| Refusals at compile time | the build's errors (`docs/guide/build-errors.md`) |
| A recorded failure, run again | `failures` and `replay` (`docs/guide/failures.md`) |
| The same input gives the same bytes | `replay --all`, for the calls that were recorded |
| Random sequences found by a seed (`src/*_fuzz.zig`) | the requests `check` makes up (`docs/guide/testing-check.md`, "Requests you did not write") |
| Simulation: faults, crashes, time (`src/sim*.zig`) | **none: the next gap** |
| A simple model checked against the real thing | **none: the next gap** |
| Every check in one command (`src/scripts/gates.sh`) | none |
| Benchmarks and guards against a slowdown | none |
| Bugs planted to prove a test notices | none |
| Our style rules (`src/tidy.zig`) | not given: style belongs to the language's tools (`decision-build-rules.md`) |

What a developer writes is their business rules, as checks on their
data; the framework does the rest. The work on the gap is
`docs/plans/check.md` (`kissly check`).

## What was designed before `check`, and why it was not built

Two designs came first. `kissly check` took the place of both on 2026-12-26.

**A model of the application, written by its developer** (annotations `[sim:model]`,
`[sim:attempt]`, `[sim:assert]`, `[sim:invariant]`, tried on paper on five kinds of
application). Each action would have had a second function that says, from a model in
memory, whether the answer was right.

- It is the strongest check there is, and it is the application written twice. A rule
  about what one action should do is its handler again, and its place is an `assert` in
  the handler (owner, 2026-12-26, `../plans/check.md`, "Whose the business rules are").
- Its rules that hold at all times over all rows (stock on the shelf plus stock
  reserved is the stock bought) came back as `rules.sql`, which waits for a real
  application with a rule that none of the primitives can hold.
- Ways of writing it that were tried and dropped there: one class with a `switch` for
  each action (three places to change for every new one); the model worked out from the
  tables (a schema says how rows are kept, not what is expected); a table of conditions
  and results in place of code (it grows into a bad programming language).
- Kept, and true of any such tool: a check that reads only its own model agrees with
  itself when the model is wrong, so **one of them must ask the database**. And the run
  is in one process and not over HTTP, since a real network and Node's own timing would
  take away the one thing that matters, the same run from the same seed.
- What no such tool finds: whether the best choice was made, whether a policy is right,
  and whether it is fast.

**A fuzzer that needs nothing from the developer** (`kissly fuzz`): random requests from
the annotations, then ids that were made used again, then each save read back and
compared. The first two are in `check`'s own requests. The third is not built: which
fields a save should have changed is not in the annotations, so it would be a guess.

## How much care a project asks for

**The person chooses: Sketch, Growing or Serious** (owner, 2026-12-29). It is one word near
the top of a project's `AGENTS.md`, with a history under it. Before, every project was
asked for the whole loop of rules, tests, attack and mending, whatever it was for, and the
person had no say in what correctness costs them.

- `kissly new` leaves it `not chosen` and says so; the agent asks
  (`../guide/level-choosing.md`). With nobody to ask it works as Growing and says so first.
- **Money and signing in keep some care at every level** (`../guide/level-floor.md`). A
  person may leave out their tests and their attack, never the rest.
- **Going up is a step of its own**: the rules nobody wrote are written from the code and
  tested, and for Serious it is then attacked (`../guide/level-going-up.md`).
- The costs it names are rough or not measured. Experiment 2 is to measure them: what a
  sketch saved, and what going up cost later.
