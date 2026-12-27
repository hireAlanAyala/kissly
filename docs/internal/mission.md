# Mission

**Kissly takes the decisions about architecture away, so that people and
their agents spend their effort writing, testing and auditing business
code.**

The owner, 2026-12-26: "My main goal is to remove decisions about
architecture and allow as much focus as possible to writing, testing and
auditing business code."

## What it asks of the framework

- **Architecture is decided once, here.** Where a request is read, where
  it decides, how it is saved, retried, recorded and replayed is the same
  in every application. The build enforces it; a page of advice does not.
- **Writing.** A file reads as its business rules: what came in, what was
  read, what was decided, what was saved.
- **Testing.** A rule is written once as something that runs, and the
  framework attacks it: twice, late, from two screens, with the worker
  dead halfway.
- **Auditing.** Someone who did not write the application can find each
  rule, see where it is held, and see what tested it.
- **The rules themselves are the developer's.** The framework gives
  primitives to state and test them, and never says what an action should
  do.

## Using it to decide

Before anything is added for an application's developer, ask:

1. Does it take a decision away, or add one? A setting, a second way to
   do the same thing or a choice of where code goes adds one, and needs a
   reason that a business rule would recognise.
2. Does it help write, test or audit a business rule? If it does none of
   the three, it is ours to hide or not to build.

When a decision cannot be taken away, there is one recommended answer
and the build says when it is not followed (`decision-opt-out.md` is how
to depart from it).

See also: `decision-build-rules.md` (what the build owns),
`decision-correctness-tools.md` (our tools become the developer's),
`decision-application-rules.md` (where a rule goes),
`decision-repeat-checks.md` (why a check is written again, not shared).
