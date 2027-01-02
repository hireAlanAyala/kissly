# Mission

**Our business mission: we engineer reliability, we sell trust.** (The owner, 2027-01-01.)

**Kissly takes the decisions about architecture away, so that people and
their agents spend their effort writing, testing and auditing business
code.**

The owner, 2026-12-26: "My main goal is to remove decisions about
architecture and allow as much focus as possible to writing, testing and
auditing business code."

## What is promised, and what is not

The owner, 2026-12-27: nothing can work out all of an application's
business rules. "That's down to the developer and it's an iteration
process of years." Kissly gets out of the way and helps them focus on it.
"We are not a crystal ball into business logic rules and their
thoroughness and correctness, but we do provide mechanically correct
server code."

- **Promised: the mechanics.** What an action writes is saved whole or
  not at all. Two changes never overwrite each other's. Every status an
  action can answer has an answer. A recorded call gives the same answer
  again. Each such promise is one that a test tries to break, and where
  one does not hold yet, the documents say so (today: work asked of a
  worker can be lost in a power cut,
  `../plans/workers-places-and-lost-work.md`).
- **Not promised: that the rules are right, or that none is missing.** No
  tool of ours says or implies it. A pass means that nothing broke in
  what was tried.
- **Between the two: changing a rule for years stays cheap and safe.** A
  rule is easy to find, to change in every place that takes it and to
  test again, and what else moved is shown. This is where Kissly's tools
  are judged: by the turns of refinement, not by the first try.

## Forced determinism

The owner, 2026-12-31: "Kissly's main job is forced determinism.
Determinism is the easy part."

Anyone can write code that gives the same answer twice. The work is that a
developer, or their agent, cannot write the other kind without being told.
So a way round it is a gap of ours, not a mistake of theirs. What is not
closed yet is listed in `decision-handler-determinism.md`, "Not caught".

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

## We are our own users

The owner, 2026-12-31: "we want to dog food kissly as much as possible to
get our users perspective and be our users then we make stuff and expose it
to them."

So when we need a tool of our own, we ask first whether it can be a Kissly
application. What is awkward on the way is a gap of ours and is written
down; what we make for ourselves goes to the user next. What must work when
Kissly is broken (the gates, the first build) stays outside it.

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

For the developer, in the guide: "With Kissly you do not design around
races, crashes or architecture" (`../guide/start.md`; the
owner, 2026-12-27).

See also: `decision-grading-tools.md` (how our tools are graded: only on
what is ours), `decision-build-rules.md` (what the build owns),
`decision-correctness-tools.md` (our tools become the developer's),
`decision-application-rules.md` (where a rule goes),
`decision-repeat-checks.md` (why code is repeated, not shared).
