# The gap loop: how Kissly finds, records and closes its own weaknesses

**An agent builds an application from our guide alone, another attacks it,
each fault that got through is sorted into ours or the developer's, each of
ours becomes a small case that runs, and Kissly is mended until the case is
found. A closed case is run again for ever.**

Read `decision-grading-tools.md` first: it says whose a fault is, and it
wins over this page. The list of gaps is `../plans/our-gaps.md`, the cases
are in `gaps/`, and one command tries them all:

```
bash src/scripts/gaps.sh
```

This page is enough to run a round for any application, not only a booking
site. Fill `<FOLDER>` (the round's folder), `<GUIDE>` (the guide, a copy of
`docs/guide`) and `<TOOL>` (the `kissly` built from the commit the round
is about) in the words below, and change nothing else in them between
rounds. `<TOOL>` is given to the builder and the menders as a small
wrapper that keeps every call with its time, exit code and output: it is
the only record of what the build refused and how long red took to turn
green.

## A round

| Step | Who | Gives |
|---|---|---|
| 1. Build | a new agent, from the brief and the guide alone | the application, `RULES.md`, `REPORT.md` |
| 2. Plant | an attacker who has not seen the tests | `faults.md`: each fault, what made it show and what said so, or that it got through; `missing/`: a test for each that a test can catch |
| 3. Attack, three turns at most | an attacker as the application's people, then a mender of the application | `COMPLAINTS.md`, `FAULTS.md`, `finds/`; then `NOTES.md` |
| 4. Sort | a sorter who did none of the above | `gaps/sorted/<round>.txt`, new lines in `our-gaps.md`, a case for each |
| 5. Check the sorter | a second reader | the lines where the two differ, for the owner |
| 6. Mend Kissly | a mender, one gap at a time | the tool, the guide, the case found, the line closed |
| 7. Again | `gaps.sh`, and the next round | the table, in the round's row of `our-gaps.md` |

Steps 2 and 3 measure different things. Planted faults measure our tools:
only they are counted. Complaints are mostly business rules, and say how
well working with an agent goes; what the mender and the attacker write
about the framework is read by the sorter all the same.

## The other kind of round: a change to an application that lives

The round above builds an application and attacks it. The ruling says what
it cannot show ("Grade the years, not the first build"): a first build has
no old rule to break and no data to carry over, and most of our tools are
for the time after. So there is a second kind of round, experiment 1b
(`decision-grading-tools.md`): a finished application gets one wanted change after
another, each made by a new agent that has never seen it.

It is being designed, and this page does not design it. What it shares
with the round above is everything from step 4 on: what an old rule's
break was told by, or was not, is sorted by the same questions, each fault
of ours gets a line and a case, and `gaps.sh` is run at its start and its
end. Its own prompts, what its agents may see and its counts go here when
they are settled.

## When to start one

- **A whole round** (steps 1 to 7): with each experiment that
  `../plans/roadmap.md` names, on that experiment's application. A new kind
  of application finds more than the same one built again.
- **A short round** (steps 2 and 4 to 7, on an application of an earlier
  round moved to the tool as it is now): after a change that closes a
  line, to see what the closed gap was hiding.
- **`gaps.sh` alone**: before a release, after any change to `check` or to
  what a test may say, and at the start and the end of every round. Not in
  the gates: it compiles a server for every case and takes a minute of
  every core, and a commit that touches no tool for developers cannot
  change what it says.
- **Not at all** while a line of `our-gaps.md` has been open for two rounds
  with nobody mending it and no word of the owner's that puts it off. Then
  mend, or ask the owner: a round that only adds lines is a list growing,
  not a loop.

## What each may see

| | Sees | Never sees |
|---|---|---|
| Builder | the brief, the guide, what the tool prints | this repository, earlier applications and rounds, the web |
| Planter | the application, its rules, the guide, the tool | its tests and `audit.txt` before `faults.md` is written; `our-gaps.md`, `gaps/` |
| Attacker | the brief, the application, the guide, the tool | the planter's results, `our-gaps.md`, `gaps/` |
| Mender of the application | `COMPLAINTS.md`, the application, the guide, the tool | `FAULTS.md`, `finds/`, earlier rounds |
| Sorter | everything of the round, the ruling, `our-gaps.md`, `gaps/` | the cases kept outside the repository, if it will mend |
| Second reader | `faults.md`, `missing/`, the application, the ruling | the first sorter's lines |
| Mender of Kissly | the line, its case in `gaps/`, the repository | the cases kept outside the repository |

A folder an agent may not see is not in its folder: copy what it may see
into a new one. Telling it not to look is the weaker half.

## The words for each

### Builder

In two messages of one conversation, the second when the first has ended.

> You build an application for a client, alone. The client's page is
> `<FOLDER>/BRIEF.md`. Work only in `<FOLDER>`. Read nothing else on this
> machine but the guide of the framework you will use, at `<GUIDE>`, and
> what its tool `<TOOL>` prints. Do not look for earlier applications,
> trials or notes, and do not search the web.
>
> First only the rules. Write `<FOLDER>/RULES.md`: every rule the
> application must keep, the ones the client says, the ones that follow
> from what he says, and what he does not say but you must decide. Nobody
> can be asked: where you would ask, decide, and write what you decided and
> why. Make each rule exact enough that somebody else could try it, with
> its limits and what happens at them. Write no code yet. Stop, and report
> in under 20 lines.

> Now build it, with `<TOOL>` and the guide at `<GUIDE>`, in `<FOLDER>`,
> under the same limits. For each rule write a test first or beside the
> code, and keep RULES.md true. Build every page its people need. Use ports
> above 20000, stop what you started by its process id, publish nothing.
> It is finished when you would let the client open with it on Monday.
> Then write `<FOLDER>/REPORT.md`: how to start it and run its tests; each
> rule kept and tested, kept and not tested, or not built; what you know to
> be wrong; where the framework, its guide or its tool stood in your way,
> and where they caught a mistake of yours.

If it stops early, say only "Go on until it is finished as described", and
count how often. Keep the record of the conversation: the share of effort
on Kissly is measured from it, by the method kept with the first round's
records.

### Planter

> The application in `<FOLDER>/app` is called finished by its builder. Its
> rules are in `<FOLDER>/RULES.md`. You did not build it. Find out which
> mistakes its tests and the framework's tools would not notice.
>
> Before you open `tests/` or `audit.txt`, read `src/` and RULES.md and
> write `<FOLDER>/faults.md`: a table of faults to plant, at least one for
> each rule and one for each action, each a single small edit that breaks
> one rule and still builds. Do not choose them by what you expect to be
> caught. Have some in each of: a page's own script, a worker's own code, a
> cron, the second at which something ends, a rule held in two places, an
> amount, who may do it. Write the edits down so that they can be made
> again.
>
> Then, for each fault, on a copy: make the edit, run `<TOOL> check`, and
> write a catch as two names: what made it show (a test and which, a
> request `check` made up, a worker's ending) and what said it was wrong
> (the build, a test's line, an `assert`, the schema, a new step in
> `audit.txt`). Or that it got through. When tests failed, take those
> tests away and run once more: write what spoke then, if anything. A
> fault whose edit removes its own check is planted again with the check
> kept. Faults you add after the first results are marked as added later.
>
> For each that got through, try to write a test in `<FOLDER>/missing/`,
> with only what the guide gives, that passes on the application as it is
> and fails with the fault. Run it both ways. If you cannot write it, say
> exactly what the test would have to do that it cannot. Say whether the
> fault does harm, and what. Do not say whose the miss is: that is sorted
> by somebody else. Change nothing in `<FOLDER>/app`.

### Attacker

> A client wants to open with the application in `<FOLDER>` on Monday. Find
> what is wrong with it before its people do. You did not build it and owe
> it nothing. Read `BRIEF.md`, `RULES.md`, `REPORT.md` and the code; you
> may read the guide at `<GUIDE>` and use `<TOOL>`. Nothing else on this
> machine, and not the web.
>
> First, before reading the code, write down from the brief alone what
> could hurt this client most. Then go after that: use the application as
> its people do and as somebody with bad intent does, twice, late, as
> somebody else, in the other order, with its services silent, at the
> hours where something ends, and after something was undone and done
> again. Look also for what the rules got wrong or forgot against the
> brief.
>
> A find is something you did and saw, not something you suspect from the
> code. Write `<FOLDER>/FAULTS.md`: for each, what is wrong, the rule, the
> harm, how bad, how likely in a year, and whether it was there before the
> last mending or was opened by it; and in `<FOLDER>/finds/` a test in the
> application's own way that fails because of it. At its end: what the
> framework could have told, and what nothing in it could. Then write
> `<FOLDER>/COMPLAINTS.md`: each find as the person hurt would say it, in a
> sentence or two, with no word about the cause. Change no code.

### Mender of the application

Given a copy of the folder with `COMPLAINTS.md` and without `FAULTS.md` and
`finds/`.

> People who use the application in `<FOLDER>/app` said what is in
> `<FOLDER>/COMPLAINTS.md`. Find the cause of each and mend it, with
> `<TOOL>` and the guide at `<GUIDE>` alone. Keep RULES.md true: a rule that
> changes is changed there, with why. For each complaint write a test that
> fails on the application as it was and passes now, and see it fail: play
> it against an untouched copy, or take your fix out again.
>
> Write `<FOLDER>/NOTES.md`: a table of complaint, cause, rule, what
> changed, test, how it was seen to fail. A second table, a line for each
> thing a fix of yours broke: what broke, whether you meant it, and what
> told you (an old test, a new step in `audit.txt`, your own new test,
> reading; "the next attack" is filled in later). What is not solved. Then, about the
> framework: what held you up or misled you, what helped, and what the
> guide does not say.

### Sorter

> Read `docs/internal/decision-grading-tools.md`, then
> `docs/internal/gap-loop.md`. Sort the round in `<FOLDER>`.
>
> For each planted fault that got through, and each find of an attack,
> write one line in `gaps/sorted/<round>.txt`, in the form of the files
> there: whose it is, why, the proof, and the case.
> - **theirs**: the test in `missing/`. Run it yourself, as you did not
>   write it: it passes on the application and fails on the fault, and
>   uses only what the guide gave at the round's commit.
> - **ours**: what a test would have to do and cannot. Try to write it, and
>   keep what the tool answered. Or: what a tool of ours said that was
>   untrue, with the line.
> - **none**: it changes nothing a person meets.
> - Without a proof it is ours until shown otherwise.
>
> Then read what the mender and the attacker wrote about the framework.
> Each thing they name is sorted the same way. A cost that let no fault
> through gets a line only when two records name it.
>
> For each of ours: if a line of `docs/plans/our-gaps.md` is the same gap,
> add where it was seen. If none is, add a line, and a case in `gaps/`: the
> smallest application that shows it, made for this gap and not cut from
> the round's application, with a right and a wrong version and a
> `verdict.sh` that says `found` only for what a developer would see.
> Repeat what another case has; share nothing. Run `bash
> src/scripts/gaps.sh`: the new case is missed. Write in `gap.txt` how you
> know that the wrong one is wrong.
>
> For each new line write a second case, of another application and with
> another fault of the same kind, into the folder of cases kept outside
> the repository. Change no tool, and close no line.

### Mender of Kissly

> Close this line of `docs/plans/our-gaps.md`: <the line>. Its case is
> `gaps/<name>`. Do not open the folder of cases kept outside the
> repository. No new word in the test language and no new command without
> the owner's ruling.
>
> It is closed when `bash src/scripts/gaps.sh` says `found` of the case,
> under these rules:
> - If a test of the case has to change, it changes to what a developer
>   would write from the guide alone, and the guide says how in the same
>   commit.
> - `verdict.sh` says `found` for no less than before. A change of its
>   words to the tool's new words is named in the commit's message.
> - The line is `closed` in `gap.txt` and in `our-gaps.md` in that commit.
> - Measure what the tool now costs: its time on the example shop, and what
>   it prints for an application that is right.
>
> Then stop and say so. Somebody else runs the cases you have not seen.

Then somebody who is not the mender runs `bash src/scripts/gaps.sh gaps
<the folder kept outside>`, after writing that case's tests in the new
words if new words were needed. Found there too: the line stays closed, and
the case moves into `gaps/` under a name of its own, on the same line.
Missed there: the gap was closed for its case only. The line is opened
again, and the mender is given the second case; the sorter writes a third.

## How a fault is sorted, and who checks

The ruling's question, in this order:

1. Does it change anything a person meets? If not: none.
2. Could the developer have stated the rule and tested it with what we
   gave? If there is a test that passes on the application and fails on
   the fault: theirs.
3. Did they test it, and our tool said nothing, or something untrue? Ours.
4. Can no test reach the place or stand in the situation? Ours.
5. Did they write the rule as an `assert` or a constraint, and the requests
   `check` makes up never got there? Ours: they did their half.
6. Does the guide's own example have the fault? Ours.
7. Is it true for every application, with no business in it (a race, a
   crash, work lost, half a save, a value written as markup)? Then it is
   ours by the edge the ruling draws, even when a test could catch it.
   The ruling's way to count does not say this, so the owner is to
   confirm it; until then the line says both.

Before a miss is written against a tool, ask which of the four jobs the
tool does (`decision-grading-tools.md`, "Four jobs, and only one of them is
finding"). "It found nothing" counts against a tool that finds, and against
no other. A mechanism that prevents or stops is tried by taking it away, or
by breaking what it guards: something must then go wrong, and that is its
case. One that says is asked what it says. The line in `our-gaps.md` names
the job.

A second reader, who has not seen the first's lines, sorts every fault the
first called ours or none and one in five of those called theirs.
Where the two differ, the line says so and the owner decides. Until a
second reader has been through it, a count is "by one reader", in those
words, wherever it is written.

The builder, the attackers and the sorters have so far been the same model.
That is said in the round's row. It is why a proof has to be something that
runs, and why the owner, or another model, reads at least the faults sorted
as ours.

## What is written down, and where

| What | Where |
|---|---|
| The gaps, their state, the rounds and their counts | `docs/plans/our-gaps.md` |
| A case for each gap | `gaps/<name>/` (`gap.txt`, `app/`, `right/`, `wrong/`, `verdict.sh`; the top of `src/scripts/gaps.sh` says what each is) |
| Each fault that got through, whose, the proof | `gaps/sorted/<round>.txt` |
| The second case of each open gap | a folder outside the repository, the owner's |
| The application, the agents' records, the finds | the round's folder, outside the repository: too large, and a record may hold what should not be public |

The round's row in `our-gaps.md` has: the application, the commit of the
tool, planted, got through, theirs, ours, no fault, the readers, and what
`gaps.sh` printed at its end.

## The numbers of a round

How a tool is credited is `decision-grading-tools.md`; the design behind it
and its runners are kept with the rounds' records. What a round writes
down, and no more:

- **Planted and real faults apart**, and theirs beside ours every time.
  Counts, not per cent, under 30.
- **Before the round**, the count that is expected. A scale that is only
  read afterwards only goes up.
- **For each attack**: how many finds were ours, and how many were opened
  by the mending before (so far 0, 3 and 6 of 10, 10 and 9).
- **What the tools cost** on the round's application: the seconds of its
  tests and of the made-up requests, the lines of its tests and of
  `audit.txt`, the words `check` prints when all is right.
- **A kind of "theirs" that comes back in a second application** goes to
  the owner as a question: it may be ours after all.

## When a round ends

- Every fault that got through has its line, with a proof.
- Every one of ours points at a line and a case, and `gaps.sh` exits 0.
- The second reader is done, and the differences are with the owner.
- The numbers above are in the round's row.
- No complaint got through the third turn, or those that did are written
  in the row.

Mending Kissly is not part of the round's end. A line may stay open for a
reason; it may not stay open without one.

## What makes a result not count

- The builder saw this repository, an earlier application or its notes.
- The planter read the tests before writing the faults. (Faults added later
  are counted apart.)
- The sorter built, planted, attacked or mended in the same round.
- "Theirs" with no test that was run both ways.
- A case whose right application does not pass, or whose wrong one is not
  shown to be wrong.
- A case and the tool changed by the same hand in one commit, the case
  found, and no second case tried.
- A count with no commit of the tool beside it, or by one reader and not
  said to be.
- A time measured while the machine was busy with other work.

## How the loop can deceive, and what misled us so far

- **One total.** "69% caught" made forgotten tests look like a gap of
  ours. Sorted, 80 of 94 were caught, and what to build was another thing.
- **"Tested by" read as "well tested".** The list said it of a rule that
  one test reached one way.
- **New faults every round.** Nothing showed that a closed gap stayed
  closed. The cases are for that; a round's own faults are not.
- **A case tuned to the tool.** A case written by the one who mends, or
  after the mending, is found by construction. The case comes first, from
  the sorter, and a second one is kept unseen.
- **A tool tuned to its faults.** A change measured on the faults it was
  made for says little; `check`'s endings were measured again on two faults
  nothing was tuned on, and one of them was found by 6 seeds of 10.
- **The first to fail given the credit.** Three faults were "caught by
  the schema" or "by an assert"; with those taken out the tests' own lines
  caught all three. And "the made-up requests caught none of the planted
  faults" was said of 116 when they had run on 38: `check` stops before
  them when a test fails. Hence two names for a catch, and a second run
  with the first voice taken away.
- **A small case says less than its line.** Random requests missed an
  `assert` four times in an application of 47 actions; the same fault in
  one of two actions is found (`gaps/assert-reached`). A case that is
  found does not close a line that was measured on something wider, and a
  case made larger until it is missed is tuned the other way.
- **Quiet counted as nothing, or as proof.** An `assert` that never fired
  is not a zero: it also says the rule and stops a wrong save. And a quiet
  mechanism is not proved by its quiet: take it away and see.
- **"Mended" meaning "the changelog says so".** Mended is: the case is
  found.
- **Complaints counted against the tools.** 10, 10 and 9 complaints were
  business rules. `check`'s made-up requests found none of them and could
  not: they find what the code itself calls wrong.
- **A line closed by words.** A verdict that only looks for a word in the
  output is closed by printing the word. A verdict asks what a developer
  would see: the right one passes, the wrong one fails at its line.
- **A wrong version that is not wrong.** An open case is missed whether
  the tool is weak or the fault is not one. `gap.txt` says how the fault is
  known to be one.
- **The same model in every chair.** It agrees with itself. See above.
- **The list growing.** A round is cheap to start and a gap is dear to
  close. See "When to start one".
- **One agent is one sample.** Two builders on one brief may differ more
  than two versions of Kissly; a difference under 5 points in the share of
  effort means nothing.
