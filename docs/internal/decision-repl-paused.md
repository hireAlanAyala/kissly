# Why `repl` stops at its first part

Decided by the owner, 2026-12-29. **Paused, not dropped.**

## The decision

`kissly repl` stays as it is on main (#196): it plays the steps of a test and
shows the page, the writes, the rows and the workers after each. Nothing is
added to it until the owner has used it on a real question and wants more.

**Why: we tried it before building the rest, and it did not help.** Eight agents
worked on one application with known faults, half of them with `repl`. Those
without it found as many faults and mended as many.

Not the reasons: it works, its design was not found wrong, and nothing technical
is in the way.

## What is paused

| Part | Where it is designed |
|---|---|
| Scratch files: `scratch/`, `new`, a file followed while it is edited, all steps played again after an edit | `../plans/repl-scratch.md` |
| `save`, which makes a test of a scratch file | `../plans/repl.md` |
| The prompt, and `back` and `more` | `../plans/repl.md` |
| An editor's file, and the guide to using it well | `../plans/repl-idiom.md` |
| A cache of played steps | `../plans/repl-scratch.md` |
| `repl dev`, from a copy of the development database | `../plans/repl-dev.md` |

Scratch files alone are about 4,300 lines by their design's count; ours have run
a third over such counts. The words the owner accepted (`scratch/`, `new`,
`back`, `more`, `save`, `repl dev`) stay accepted.

What stays on main is kept working: its tests run in the gates, and a fault in
it is mended.

## Why we thought it would help

- An agent that builds an application guesses what its code does. To look
  should be quicker than to guess.
- The owner wanted Lisp's way of working: a running program, asked small
  questions, its answers kept as tests.
- The parts were there. The test runner's player already made every step.

The doubt was known from the start: of 49 real mistakes in our trial
applications, two were a plain slip in one place. Most were rules that meet, or
a service that answered late. So the first part was built alone, and tried
before the rest.

## What the trial showed

The whole of it is in `../plans/repl-trial.md`. The application was a booking
site of about 2,300 lines with 19 known faults, each with a test that fails.
None of the agents had used Kissly before.

| | With `repl` | Without |
|---|---|---|
| Faults found, two agents each | 12 and 18 | 15 and 21 |
| Of the 19 known | 9 and 9 | 10 and 11 |
| Plays of `repl` while finding | 2 and 7 | |
| Complaints mended, two other agents each | 7 of 7, both | 7 of 7, both |
| Time to mend | about 20 minutes each | about 20 minutes each |
| Plays of `repl` while mending | 0 and 4 | |

Eight hidden tests were then run on the four mended applications. All four gave
the same result.

**Why it did not help, as far as we can see:**

1. Every agent read all of the source first, listed what looked wrong and wrote
   tests. None explored.
2. A failed test already shows the page, the writes and the line. That is most
   of what `repl` shows.
3. What it alone does is to go on past the end of a test: what happens three
   hours later. One agent used that.

## What slowed them instead

This is where the time goes now.

- All four that mended wanted to run a worker's own code, the code that charges a
  card or sends a mail. No test runs it. It was also behind 11 of the 49 real
  mistakes (`../plans/worker-code-tests.md`).
- All eight met the limit on how far a test may move time, and the four that
  mended changed the application's design to stay under it.

## What the trial does not prove

- **Nothing about a person.** Every user of it was an agent, and an agent holds
  the whole application in mind. A person does not. That is why this is a pause.
- **Not that it is equal.** Two agents a side show only a large difference. The
  lower counts with `repl` do not show that it harms either.
- **Nothing about a large application**, which cannot be read whole.
- **Nothing about the paused parts.** They were not built. The case against them is
  that they make a tool quicker to use which hardly anyone reached for: 13
  plays by four agents.

## What was rejected

- **To build scratch files now and try again.** They cure slow and repeated
  plays. No agent stopped using `repl` because it was slow; they did not need it.
- **To take `repl` out.** It costs little to keep, and a person has not tried it.
- **To run a larger trial of agents.** It would cost days to settle a small
  difference, and could not speak for a person.

## What opens it again

Any one of these:

1. **The owner uses it on a real question and wants the next part.** This is the
   test that has not been done. That part is built first, whichever it is.
2. **A person who builds with Kissly** asks for it, or is seen to put prints in
   the code to learn what a step did.
3. **Agents fail on an application too large to read whole**, for want of
   seeing what happens. The later experiments' records are looked at for this.

These do not: that Lisp has it, that the design is ready, or that it would be
quick to build.

If it opens, begin with `../plans/repl-scratch.md` and what the advisers changed in
it. If the owner tries it and has no use for it, whether to take it out is asked
then.

## Where the evidence is

The faults, the agents' own reports and the eight applications as they left them
are on the owner's machine in `/mnt/ssd/precious/kissly-designs/repl-trial`, which is
backed up. That `repl` plays steps and evaluates no code is another decision,
and stands: `decision-repl-steps-only.md`.
