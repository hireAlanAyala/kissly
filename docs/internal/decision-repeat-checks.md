# Code is repeated, abstractions have to earn their place

The owner, 2026-12-27: "we are allergic to abstractions and we value
repeated correctness."

And the same day: "I don't believe that most of the time DRY code is
good. I believe in WET code", after Dan Abramov's [The WET
Codebase](https://overreacted.io/the-wet-codebase/): strict adherence to
code free of duplication "inevitably leads to software we can't
understand".

**Repeating is the default, for all code. Sharing has to earn its place.
A decision is written where it is taken, again in every place that takes
it. A fact is kept once.**

## What is repeated, and what is not

| | | Example, the booking application |
|---|---|---|
| A decision | Written in every action that takes it | `if (upcoming.n >= upcoming_max) return "three_already"` stands in `create_booking` and in `accept_offer` |
| A check on data | Again at each boundary it crosses | Before it is saved, by the schema, when it is read back |
| A test's steps | Written out in every test, but for the way to its start | A test of cancelling twice cancels twice, in its own lines |
| A fact | Once | The limit itself, `upcoming_max = 3`; a room's price |
| A calculation | One function, called by name | `refund_for(paid, starts_at, now)` |

A calculation earns its place when two answers that differ would be a
fault: the refund the page promises and the refund that is paid. That
two pieces of code look alike does not earn it. A helper that decides for
its caller never does: the caller's file no longer says what it refuses.

## Why

- **The file says everything it can refuse.** Someone who audits an
  action reads one list from top to bottom (`mission.md`).
- **A second check is a second chance.** TigerBeetle asks for two
  different code paths for every property it holds ("pair assertions").
- **An abstraction leaks.** The first caller that differs gives it a
  flag. After that, a change for one caller is a change for all of them.
- **Typing is no longer the cost.** Reading is.

TigerBeetle does it so. `create_transfer` and
`post_or_void_pending_transfer` each list their own refusals, a line
each. Its state machine's tests write their accounts out again in every
test, and have a `setup` step that writes a balance straight into the
database (`src/state_machine_tests.zig`), so that a test need not make the
transfers that lead to it. Kissly has no such step: TigerBeetle writes the
state and the code that owns it, and an application's test that wrote rows
could begin where its actions never lead. Its style guide allows "only a minimum of excellent abstractions"
and says that they are "never zero cost".

## What it costs, and what pays for it

A rule changed in one action can be forgotten in another. That is the
true argument against this, and it is not answered by care:

- Every action gets a test of its own for each thing it refuses.
- The schema holds, for all of them at once, what one row can say.
- After the tests are written, each rule is broken on purpose, one action
  at a time, to see that a test notices. In the booking application this
  found three tests that proved nothing. A second agent then planted 88
  faults, and 24 passed the tests, most of them a rule tested in one action
  and not in its sibling. So this step is not optional, and `check` should
  come to do it (`../plans/mvp-2.md`).

## Using it

Before adding a helper, a base, a wrapper, a shared fixture or an
include, in the framework or in an application, ask what a reader of the
calling file can no longer see. If it is a decision, write it out.

If the repeated thing is long, make it shorter; do not hide it.

**Amended, 2026-12-27: signing in.** This page said that signing a person
in takes six lines of a test and "stays so for now". It was counted: 37%
of the lines of the booking application's tests, and each of the four
agents that worked on it wrote a script to produce them. Lines that a
script writes are read by nobody. The owner approved one line in their
place, `ann plays sign_in {"email": "ann@example.com"}`, for steps written
once in `tests/sign_in.steps` (`../guide/testing.md`).

- **Why this.** The steps are the real actions, so a sign-in that breaks
  still breaks the tests. The idea noted here before, actions that live in
  `tests/`, would drift from what production does: a person would be
  signed in by code that no customer runs.
- **Why it is no shared fixture.** The way to where a test begins is not
  what the test decides. What it is about, its own steps and what it
  expects of them, stays written out: that rule stands, for tests as for
  handlers. So a list takes no condition and plays no other list, all it
  is given is on the line that plays it, and a failure shows both places.
- **What nothing holds.** That a test plays a list only for what it is not
  about is a rule for its writer and its reader. No tool can tell.

Still refused: a way for a handler to know that it is being tested, since
the tests would then prove code that production does not run.

This is about people's code and ours alike. It is no reason to keep two
copies of a table, a constant or a list: those are facts.
