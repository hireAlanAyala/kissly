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
   nothing, or something untrue, it is ours. If they wrote the rule as an
   `assert` or a constraint and our random requests never got there, it is
   ours: they did their half. If the guide's own example has the fault, it is
   ours. Some faults change nothing a person meets: they count for nobody.
2. **Report the two apart.** One total of both says nothing.
3. **Help counts in part.** A tool need not find a fault alone. It counts
   when it shows some of a fault, makes another tool able to find it, or
   shortens the way to its cause (the owner: "any movement towards
   correctness counts a little"). Do not give all the credit to whatever
   failed first.
4. **Write a catch as two names**: what made the thing happen (a test, a
   random request, a worker's ending) and what said it was wrong (a test's
   line, an `assert`, a constraint, a new step in `audit.txt`). Then take the
   tool away and run again: did anything else speak? Counts, no points.
5. **Keep planted and real faults apart.** A planted one tests whether a
   written rule is held. Real ones are mostly rules nobody wrote.
6. **What a tool costs counts too**: its time, what an agent has to read,
   its false alarms. A tool can still be found not worth it.

## How an experiment runs, and why there are four

Four stages of work, each ended by an experiment (owner, 2026-12-27). **What an
experiment finds is mended before the next stage starts.** Which are open:
`../plans/roadmap.md`, "Experiments and trials". A round in full, with the words for
each agent: `gap-loop.md`.

1. A new agent builds the application from our documents alone.
2. A second agent, who knows the business rules, attacks it.
3. What got through is mended, and it is attacked again: three turns at most. When
   complaints fall on one part twice, its rules are written again as a whole.

The same numbers are written down each time: the share of the effort spent on Kissly and
not on the business (the aim is under 10%), the faults of ours that an attack found, and
the faults that a mending made.

**Experiment 1, the booking application built a second time**, 2026-12-28:

| | First build | Second |
|---|---|---|
| Effort on Kissly, two readers | 23.2%, 20.9% | 16.3%, 14.7% |
| Faults the first attacker found | 14 | 10 |
| Planted faults caught | 64 of 88 | 80 of 116 |

Not under 10%, and one run: the gain is about the size of the method's error. None of
the faults was a double booking, a double charge or a lost save. Mending made faults of
its own in every turn after the first, and five of the last eight came from writing the
worst part again as a whole. So the loop stops at three turns, and a fourth is not
bought.

**Experiment 1b, a year of changes**, was parked by the owner after request 4 of 9 (2026-12-28).
No booking or payment of before was lost and every hidden test passed; one button on the
booking page broke, and the agent that checks found it. When it is taken up: requests 5
to 9 once each, on the Kissly of that day, and the three tries with a card made early
once more, to stand beside request 9. **What they are for is the missing pieces of Kissly
they show**; what they cost comes second. The comparison with Next.js gives both
applications the same year.

## Grade the years, not the first build

The owner, 2026-12-28: "First build is always the easiest object to write. I
think a lot of our tools come in: maintaining an application and upgrading it
over time; adding new business rules; holding business rules up to par."

A first build has no old rule to break, no data to carry over and no code that
somebody else wrote. So it cannot show what most of our tools are for: a test
kept from last month, a changed line in `audit.txt`, a migration checked
against the schema, a recorded call played again. A fault planted in a
finished application is closer, but it is one changed line and not a change
somebody wanted.

What to grade, then, is a change to an application that lives:

- An old rule that the change broke: who told, and before or after it was
  done? One broken on purpose is not a fault, if it was said.
- What a new agent had to read before it could make the change.
- Whether the tenth change costs more than the first.
- Data and open pages of the version before: do they survive?

The first build stays worth measuring for one thing: how much of the effort
goes to Kissly.

### How the years are measured

From experiment 1b, 2026-12-28: one finished application, given one wanted
change after another.

1. **Say what each result will mean before there is one.** Written into the
   plan, so that nobody can read a number their own way afterwards. The owner
   expected a rising cost to be called a failure, and it is not one by itself.
2. **Each change is made by a new agent** that has never seen the application.
   It gets the owner's words and nothing of what we look for.
3. **Hidden tests judge it**, written before from the rules and the request.
   One that fails is read before it is counted: eight failed in the two runs
   of request 04, and none showed a fault. They asked for our wording, or for
   more than the request.
   The proof is to play the test again with only that part changed.
4. **Old data goes through each change**, and every row and sum of money is
   compared with before.
5. **Another agent looks for faults** and brings a failing test for each. We
   play those tests ourselves, on the version before as well: a fault that was
   there already is not the change's.
6. **Cost is output tokens of all the agents together.** Minutes follow the
   machine's load, and dollars change when a run is stopped and goes on.

### How the numbers are read

| Seen | Read as |
|---|---|
| A change costs more because the application has more rules | usual, and nothing against Kissly |
| It costs more because the agent fights Kissly, or untangles code the change is not about | ours: a gap to mend |
| Older features break more often | the real warning, also when the cost stays the same |
| A piece of Kissly is missing | the best thing such a run gives |

- **Compare a change only with itself**: the same request made early and made
  late, on the same Kissly. A large request beside a small one says nothing.
- **One run is a hint.** Two runs of the same request left entirely different
  faults, so a difference of one or two is luck until it is seen again. Two
  or three runs of each way, before something is made standard because of it.
- **Do not judge before the last check is in.** The correctness agent looked
  like a clear gain until the final reader had been through its second
  request; then it was not.
- **Other frameworks**: a claim that their applications grow dearer faster
  needs the same year of changes given to both. A comparison of first builds
  cannot show it.

## So that the edge is not an excuse

Calling a miss "the developer's" is easy, so it needs proof: a test that
passes on the right application and fails on the fault, written with what
the developer had. Somebody who did not write that test runs it. Without it
the miss is ours until shown otherwise.

## What this has already changed

The second booking application, 116 planted faults, 36 not caught. Read
as one total, that was 69% caught, and forgotten tests looked like a gap of
ours. Sorted:

- 22 are the developer's: for each there is such a test, and it passes on
  the application.
- 12 are ours: 5 in code no test runs (page scripts, a worker's own code), 7
  in situations no test can stage (a lost worker, the second between two
  runs of a cron).
- 2 change nothing a person meets.

Of the 80 that were caught, 76 broke a rule the developer had tested, and
every one of those 76 was held. The other 4 were shown by us alone or first:
the build and `audit.txt`. So: 76 tested rules, all held; 16 ours, 4 shown;
22 the developer's. What to build is page tests and a way to stage a hard
moment, and random requests that go further: with the tests taken away they
found none of 16.

Of 29 faults that three attacks found (10, 10, 9), 26 were business rules
nobody had written and 3 were ours. Six of the last nine were made by the
mending before. That grades the way of working with an agent, not the tools.

## What it rules out

- A tool that guesses which rule is missing, or says that none is.
- A claim that Kissly makes an application's business rules right.
- Holding a forgotten rule against a tool, or counting one as its success.

See also: `mission.md` (what is promised), `decision-correctness-tools.md`
(our tools become the developer's), `decision-order-and-repeats.md` (the
same edge, for the order of a person's actions).

## An assert that never fires is not a zero

(Owner, 2026-12-28: "If most don't trigger I'd call it a blessing. But they
also act as correctness and documentation of the business rules.")

Counting what an `assert` *found* sees one of its three uses. It also says the
rule where the next person changes it, and it stops a wrong save on a live
site that no test thought of. So count as well:

- how many of the application's rules that must always hold have one, and
  which have none. The booking application had 12 for 74 rules;
- over the years, whether a new person or agent read it before changing the
  rule, and whether it stopped a change that broke one.

## Four jobs, and only one of them is finding

The same holds for every mechanism we have (2026-12-28, from the owner's
question). Ask which jobs it does, and count each its own way:

| Job | Examples | How it is seen |
|---|---|---|
| **Prevents**: the mistake cannot be made | one change at a time, a save is whole or not at all, a build error | what attackers tried and could not do; how often the build refused, and what would have happened |
| **Stops**: the mistake is made and does no harm | `assert`, a constraint, a write's `rows` | what it refused, in tests and on a live site; which rules have one |
| **Says**: the next person knows the rule | `RULES.md`, an `assert`, a test's name, `audit.txt` | whether it was read before a change, and whether the change was right |
| **Finds**: the mistake is shown | tests, random requests, replay | planted and real faults; how long from the fault to its cause |

- **The stronger the job, the less there is to count.** Four attacks on the
  booking application found no double booking, no double charge and no lost
  save. A count of faults found gives the mechanisms behind that nothing.
- **A tool that finds little may belong to another job.** Before calling it
  weak, ask what it says or stops.
- **A quiet mechanism is not proved by its quiet.** Take it away, or break
  what it guards, and see that something goes wrong. If nothing does, it
  earned nothing.
- **Move a mistake up the table when it is ours**: from found, to stopped, to
  impossible.
