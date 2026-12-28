# Grading what we give developers

**A tool of ours is graded only on what is ours to do. A rule nobody thought
of, or a test nobody wrote, is never a miss of Kissly's.**

Read this before you measure a correctness tool, an experiment or a change
made for developers, and before you believe a number somebody else measured.

The owner, 2026-12-28: "Nothing can guess or help with business rules the
user didn't think of or tests they forgot to write for the most part. The
business domain is too messy with too many details that why it's their
responsibility. We need to grade our tools at the edge and within our
responsibility." And why it is written down: "any results not seen by this
[lens] could skew us in the wrong direction."

## Where the edge is

| The developer's | Kissly's |
|---|---|
| Thinking of the rule | Holding the rule once it is written |
| Writing its test | Making every rule possible to test |
| Deciding what should happen | Showing which written rules no test reaches, and never saying "tested" for more than was |
| | Races, crashes, lost work, half a save |
| | An error that leads quickly to its cause |

It is the line of the essay "Responsibility" (`site/docs/essays/`): true for
every application, ours; depends on the business, theirs.

## How to count

1. **Sort first, then count.** For each fault ask: could the developer have
   stated the rule and tested it with what we give? If yes and they did not,
   it is theirs. If they could not, because no test can reach the place or
   stand in the situation, it is ours. If they did and our tool said
   nothing, or something untrue, it is ours.
2. **Report the two apart.** One total of both says nothing.
3. **Help counts in part.** A tool need not find a fault alone. It counts
   when it shows some of a fault, makes another tool able to find it, or
   shortens the way to its cause (the owner: "any movement towards
   correctness counts a little"). Do not give all the credit to whatever
   failed first.
4. **What a tool costs counts too**: its time, what an agent has to read,
   its false alarms. A tool can still be found not worth it.

## So that the edge is not an excuse

Calling a miss "the developer's" is easy, so it needs proof: a test that
passes on the right application and fails on the fault, written with what
the developer had. Without that test the miss is ours until shown otherwise.

## What this has already changed

The second booking application, 116 planted faults, 36 not caught. Read
as one total, that was 69% caught, and forgotten tests looked like a gap of
ours. Sorted:

- 22 are the developer's: for each there is such a test, and it passes on
  the application.
- 14 are ours, or partly: 5 in code no test runs (page scripts, a worker's
  own code), 9 that no test can stage, or that hardly matter.

So 80 of 94 were caught, and what to build is another thing: page tests,
and a way to stage a lost worker. This first sorting is by one reader and is
being checked.

Faults found by attacking an application again and again (10, 10, 9)
are mostly business rules. They grade the way of working with an agent, not
the tools.

## What it rules out

- A tool that guesses which rule is missing, or says that none is.
- A claim that Kissly makes an application's business rules right.
- Holding a forgotten rule against a tool, or counting one as its success.

See also: `mission.md` (what is promised), `decision-correctness-tools.md`
(our tools become the developer's), `decision-order-and-repeats.md` (the
same edge, for the order of a person's actions).
