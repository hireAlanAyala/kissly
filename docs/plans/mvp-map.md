# The map to MVP 2.0

The goal: someone else runs Kissly on their own computer, with tools that
show their application is right.

This page is the whole of it, in order, under simple names. The detail,
and every small thing found on the way, is in `mvp-2.md` and the page
named beside each line. Update the state here when something lands.

Four stages, each ended by an experiment (owner, 2026-12-27). **What an
experiment finds is mended before the next stage starts.**

## The order now

**A person comes before the hardening** (owner, 2026-12-29). No large new syntax
is left that would change what they write: what is planned adds to it. So
somebody else runs Kissly on their own computer, with nothing important in it,
as soon as what is below is done.

**The schedule** (2026-12-30). The days are aims: something is done when its
checks passed and an attacker found nothing serious, not when its day comes.
Work in one row goes on side by side; a row waits for the one above.

| Days | What | Why then |
|---|---|---|
| to 4 Jan | **Land what is open, and go on with the core** (owner, 2026-12-30: now, as so much waits on it). `dev` repaints the open page (#218, in); the groundwork for the core (#219, in); `kissly benchmark` after a second attack | Open branches grow old, and the core touches the same files |
| 5 to 8 Jan | **The core, and TypeScript on it** (`sidecar-core.md`, steps 3 to 6). Beside it: our documents put in order (item 7); TigerBeetle's fifteen faults that are still ours; the errors somebody new meets first (`errors.md`) | The core is the largest risk left, so it comes first and has the most days to be watched |
| 9 to 12 Jan | **The core attacked, compared with the old one, watched**. The checksum is removed (step 7). Beside it: what we measure of Kissly itself (`measuring.md`) | The checksum went without its days of waiting: a count over much traffic stands in for them |
| 13 to 14 Jan | **Brand-new machines** (`fresh-machines.md`) and **experiment 2**, a new application from the guide alone: the rehearsal | Both must try what the person gets |
| 15 to 18 Jan | What the rehearsal showed is mended. **0.1.0** (`versions.md`), problem reports by hand (`problem-reports.md`), and a program beside `kissly` (item 6) | |
| from 19 Jan | **The first person.** Then Zig in the sidecar, then plugins. Live pages for 1,000 people (`live-1000.md`) after them, or sooner when somebody meets the limit | Live pages work and are stable at 64 watchers (owner, 2026-12-30: later) |

If it runs late, the person comes later: nothing is cut. If the core is not
sound by 12 January it is looked at again, before more is built on it.

What the owner decides, by when: that 0.1.0 is released, and who the first
person is, both by 15 January.

What each is, and what is left of it:

1. **`dev` repaints the open page** (owner, 2026-12-30: before the person):
   after each save, keeping what is typed, and a changed stylesheet is swapped
   in place with nothing compiled (`../internal/decision-dev-repaint.md`).
2. **A benchmark of one's own application** (owner, 2026-12-29: before the
   person): `kissly benchmark` runs an earlier version and this one side by
   side and says which action got slower (stage 4). Before experiment 2, so that
   its agent tries it. Built, with the three rates (2026-12-30):
   `docs/internal/decision-user-benchmark.md`.
   - Then **what we measure of Kissly itself** (owner, 2026-12-30): the sidecar
     bridge's parts, then a whole TypeScript application and the steps of a
     save, kept for every change on main (`measuring.md`).
3. **One core under every sidecar, and TypeScript on it** (owner, 2026-12-30:
   "before the first person"): the hole in the hand-off closed, and the
   bridge's checksum removed (`sidecar-core.md`, steps 1 to 7: all in).
4. **What TigerBeetle changed since we copied from it** (owner, 2026-12-30:
   before the person). Each change of theirs to a file we inherited is taken, or
   refused with its reason written down; faults they mended first.
   - [x] The list (2026-12-30): 71 files began as theirs, all from their commit
     5d934474e of 2026-02-21. They have mended 64 faults in them since; 18
     faults are still in ours, four of them in the server a user runs. Kept
     outside the repository for now, with the scripts that made it.
   - [x] Three taken first (#217): a comparison our compiler can get wrong, the wait for
     a killed server's lock, CI's actions named by commit.
   - [ ] The rest of the 18, each taken or refused with its reason.
   - No throughput is lost by it: measured before and after.
   - After the person: their new event loop, what they made faster, Zig 0.16
     (decided on its own, never together with their fixes), and what else of
     theirs is worth borrowing (`todo.md`, "TigerBeetle: their larger new
     pieces").

5. **Brand-new machines, again**, with nothing asked of us; **experiment 2**; the
   errors somebody new meets first; **0.1.0**, and how they get a copy; problem
   reports by hand. Their pages are named in the table.

6. **A program beside `kissly`** (owner, 2026-12-30). `kissly NAME ...` starts
   the program `kissly-NAME`, with the rest of the line as it was typed, when
   `NAME` is no command of Kissly's own: what git does for its own. So a tool
   for one host is its own program with its own releases, and is used as if it
   were part of Kissly, which knows nothing about it. A few lines in `cli.zig`,
   to settle there: only programs on the `PATH`, never one of the project's
   folder, and a name with no program is refused as an unknown command is now.
   The install script can fetch such a program with Kissly.

7. **Our documents put in order** (owner, 2026-12-31), from 5 January, beside
   the core. An agent reads and proposes; every deletion is checked, and the
   owner sees the list first.
   - [x] `CLAUDE.md`: its tables of files are a page of their own,
     `docs/internal/files.md` (2026-12-31, sooner than planned: the file was
     at its size limit, and each open branch had a row to add).
   - [ ] The plans: 94 files. What was decided for good moves to
     `docs/internal/`, and a plan that is built is deleted. One roadmap, not
     three.
   - [ ] `todo.md`: one line for each item, under now, later and parked. The
     reasoning goes to the page the item belongs to.
   - [ ] The decisions: each of the 80 begins with what was decided, why, what
     was refused and what would open it again. An index names them all.
   - [ ] The old pages: what is still true of `architecture.md` and
     `framework-design.md` moves to `dots.md` or a decision, and they go.

8. **One processor: one experiment** (owner, 2026-12-31), after 4 January:
   check once, then sleep only when another program wants the processor. What
   each result leads to is settled in `one-core.md`.

9. **A passkey sign-in and "Sign in with Google" as plugins, with nothing
   changed in Kissly** (owner, 2026-12-31), after 4 January: the proof that `signIn` is enough
   for ways of signing in that did not exist when it was made. What passes and
   what fails is in `../internal/experiments.md`, "What to try next", 13.

10. **Plugins, after Zig in the sidecar** (owner, 2026-12-31): the steps in their
    order, with the design of a checkout, are in `plugins.md`, "The order it is
    built in".

11. **"Lifecycle", not "phase"** (owner, 2026-12-31): the word for route, prefetch,
    handle and render. New text uses it already. The rest is renamed in one change
    (`todo.md`, "Lifecycle, not phase").

12. **An address for each language** (owner, 2026-12-31): `/typescript`,
    `/typescript/docs/actions`, and `/` sends to one of them. Before the launch, so
    that no shared link ever moves (`languages-and-addresses.md`).

13. **An adapter for Blood or Rattle** (owner, 2026-12-31), after Zig in the
    sidecar: both are tried, one is chosen, and it gets its own home page
    (`languages-and-addresses.md`).

Done of this list: a trial copy that sends nothing (#199), a worker's own code
in `check` (#202), and what a page shows by CSS selector and count
(`../internal/decision-test-format.md`).

**Four things in their own order** (owner, 2026-12-30: "we want to do a checksum,
we want to do the benchmark, we want to do the zig sidecar correctly, and after
that we want to do plugins"):

1. **The bridge's checksum**: the known hole fixed, the transfer test passed,
   then the checksum removed. Done (protocol 32; `adapter-kit.md`). It needed one core under every sidecar, TypeScript first
   (`sidecar-core.md`).
2. **`kissly benchmark`**, item 2 above. It is being built, so it is finished
   first.
3. **Zig in the sidecar, done correctly**: a whole adapter that passes what
   TypeScript's does (`adapter-kit.md`).
4. **Plugins**, which are written in Zig and so rest on the three before.
   - Once that system is done: **the code map as a plugin**, so that any project can
     have it (owner, 2026-12-31). Until then it is a one-off page, and nothing is
     built for it (`code-map.md`, "As a plugin").

After that person: the rest of stage 3, experiment 3 with the Next.js
comparison, and rows compared with files. And **less on the server's disk**
(owner, 2026-12-30): what can be copied to a bucket and fetched when it is
wanted (`todo.md`, "What a server keeps on its disk").
**Before anyone puts a site online that matters**: experiment 4, the owner's own
application on a real server.

The stages below say what each thing is. Where their order differs, this one
holds.

## How an experiment runs

1. A new agent builds the application from our documents alone.
2. A second agent, who knows the business rules, attacks it.
3. What got through is mended, and it is attacked again: three turns at most.
   When complaints fall on one part twice, its rules are written again as a
   whole.

The same numbers are written down each time: the share of the effort spent
on Kissly and not on the business, the faults of ours that an attack found,
and the faults that a mending made. **Before reading them, sort each
fault into ours and the developer's**
(`../internal/decision-grading-tools.md`): only the first kind says anything
about Kissly. Ours go on the list in `our-gaps.md`, and stay there until
a tool finds them.

## Stage 1. Land what is written

| Name | What it gives | State |
|---|---|---|
| Full disk, clock jumps | No save lost when the disk fills; one wrong clock does not spoil later dates | built: 0.1% more work for a transfer, counted |
| Server guide | How to put a site on the internet (`../guide/on-the-internet.md`) | built |
| Syntax fixes | Five small rules already decided (`mvp-2.md`) | built |
| Random requests | `check` invents requests and finds what tests miss (`check.md`) | built |
| Failed saves | A save that was not done goes to `catch`; no answer is said (`../internal/client-heavy-pages.md`) | built |
| Fair workers | One slow service does not stop the others (`workers-places-and-lost-work.md`) | built |
| Shared steps | A test signs a person in with one line, `ann plays sign_in {...}`, through the real actions (`mvp-2.md`) | built |
| Safe start | A real site does not start with a missing or weak key | built |
| Recipes | One source of truth; Ask, don't trust | built |

**Experiment 1: the booking application again**, the same brief, a new
agent. Is Kissly under 10% of the effort now? Run on 2026-12-28, at #174.

| | First run | This run |
|---|---|---|
| Effort on Kissly, two readers | 23.2%, 20.9% | 16.3%, 14.7% |
| Faults the first attacker found | 14 | 10 |
| Planted faults caught | 64 of 88 | 80 of 116 |

Not under 10%, and one run: the gain is about the size of the method's
error. The faults were business rules; none was a double booking, a double
charge or a lost save. Turn 1 mended all ten. The second attacker found
ten more, three of them made by the mending; the third nine, six of them so
made. For the third mending the part most complained of was written again as a
whole, and the fourth attack found six, and two choices that do harm. Five of
those eight came with that mending. The loop stops here.

**Experiment 1b: a year of changes** (owner, 2026-12-28: the first build is
the easiest part; our tools are for the time after). The same application,
finished, gets one wanted change after another: a new rule, a rule changed, a
table changed with data in it, a new Kissly. Each is made by a new agent that
has never seen it. What is counted: `../internal/decision-grading-tools.md`,
"Grade the years". Designed: nine requests in the owner's words, each judged
by a sealed copy of the application's own 127 tests. Its faults are left in, to
see who finds them. The first four requests are run once the gaps below have
landed, as the first request is the move to that Kissly.

**Kissly's own gaps it showed**, mended now (owner, 2026-12-28: "Fix our
own gaps"):

| Name | What it gives | State |
|---|---|---|
| Page tests | A page's own code runs in `check`, without a browser; it presses the buttons a page offers (`page-tests.md`) | building |
| Honest `audit.txt` | A rule tested in one way only does not read as tested; a test ends without a wait tuned by hand | building |
| Guide's gaps | Sign-in by mail, forms, never charging twice, limits that lock somebody out | built |
| Agent file | `AGENTS.md` in each new project: the loop of rules, code, tests, attack and mending (since 2026-12-29 as much of it as the project's level asks), and TigerBeetle's practices for application code. A copy of the guide in `framework/guide/` | accepted by the owner, 2026-12-28; building |
| A cron that runs late | `end_overdue runs 20s late`: a test can stand between two crons; random requests make crons late by themselves | accepted by the owner, 2026-12-28; building |

Its first requests are done (2026-12-28): the move to a new Kissly, a card
rule, the terms of cancelling, two prices for a room. No booking or payment
of before was lost, and each passed all of its hidden tests. What broke once:
a button on the booking page, found by the agent that checks.

### Requests 5 to 9: parked

Parked by the owner, 2026-12-28. When they are taken up: once each, on the
Kissly of that day, and the three tries with a card made early once more, to
stand beside request 9. **What they are for is the missing pieces of Kissly they
show**; what they cost comes second. How they are run and read was decided
before them: `../internal/decision-grading-tools.md`, "How the years are
measured". The comparison with Next.js gives both applications the same year of
changes.

### What is left of this stage, ranked

Ranked again on 2026-12-28 (owner). What loses somebody's data comes first,
then what stops others from landing, then what the experiment asks for.

| | Name | What it gives | State |
|---|---|---|---|
| 1 | Land what is written | Page tests, the agent file, a file that nobody else can claim, GitHub's checks in parts | done (by #185) |
| 2 | Safe updates | A start that fails changes no table; a stop finishes the requests it holds | done (#185) |
| 3 | A reset that cannot reach a site | The database says whether it is a site's or for development | done (#187) |
| 5 | Fresh machines, the mends | What the first round found (`fresh-machines.md`) | building |
| 6 | The name, then the command line's words | One run of the script, when few branches are open; the help after it or with it | done: the words (#187), the name (#191), then the folder of the core, `src/dte` (#192) |
| 7 | Experiment 1b, the rest | More time added to a booking; then two requests again with a **correctness agent** beside the main one (`specialist-agents.md`): does an agent that knows only tests, `check` and `replay` leave fewer rules untested, while the main agent reads less? | adding time: done, no hidden test shows a fault (162, two of them wrong themselves); a reader found three smaller ones. The repeats: done, once each. The agent helped where a rule changed and not with the large feature, so it is not made standard; more runs later (`specialist-agents.md`) |
| 8 | Changing a rule, old promises kept | A recipe: the row remembers its terms, one function decides, both are tested | done: "Keep old promises" (`site/docs/recipes/keep-old-promises.md`) |
| 9 | Clear errors | The ones that cost the experiment's agents the most first (`errors.md`) | one shape for every error: done (#190). Next: the line of a failed save (step 3), then the rest of the steps |
| 10 | The guide in sections | One page to begin with, then pages that are each read alone. What the experiment's agents opened decided the cut | first page and shorter pages behind it done (#189); a new agent tries it in experiment 2 |
| 11 | Tests say what they do not check | `given` required, a `hides` that some test shows, and `check` runs the calculations' tests too, with one result (`../internal/decision-test-format.md`) | done (#186) |
| 12 | Tests from old rows | A test begins from rows kept before a rule changed (`../internal/decision-test-format.md`) | done (#186) |

1 to 6 change Kissly and go on beside 7, whose Kissly no longer changes.

(Number 13, one core, was taken up again on 2026-12-29.)
Number 4, when a save is saved, and number 13, one core, were put off until after
the first outside people (owner, 2026-12-28: few will notice, and what they
tell us is wanted early). The guide says both to whoever puts a site on the
internet.

## Stage 2. What a real application needs

| Name | What it gives | State |
|---|---|---|
| Files | A page sends a photo, a worker reads it, end to end (`pack.md`) | built (#179) |
| Files kept for good | A row decides whether a file stays: `ctx.packs` tells an action what came with the call, `packDelete` ends a file, limits the site's owner sets (`files-for-good.md`, steps 1 to 3 and 5) | done, #188; `restore --as=site` or `--as=trial` is always given, #197 |
| A trial copy sends nothing | A copy of a site restored as a trial holds back its scheduled jobs and its workers until its owner turns them on, so that it charges no card and sends no mail (owner, 2026-12-29) | done, #199: none runs but those a start names, `--run=<names>` |
| Webhooks | Another service's message is a reason to ask that service: the recipe "Ask, don't trust". Checking a signature (`webhooks.md`) waits for a service that cannot be asked | built |
| Names | The names of the commands, the shape of a project (`syntax-audit.md`, 14 to 16); `ctx.dispatch` becomes `ctx.call` | built |

**Experiment 2: a new application that needs all of it**, repair jobs with
photos, card payments and a slow outside service. Can someone build a real
application without us?

## Stage 3. Stronger `check`

The first ones were kept by the owner on 2026-12-29, when every idea so far was
sorted into kept and dropped, with what the real mistakes of our applications say
(`ideas-kept-and-dropped.md`).

| Name | What it gives | State |
|---|---|---|
| A worker's own code | Run against a stand-in for the outside service that is slow, fails or never answers (`worker-code-tests.md`). The other largest cause, 11 of 49 | the part that needs no new words is built (2026-12-29): each worker a test ends is run in a process with no network but a stand-in, against six failures, and `workers.txt` is what it did. Open: where a worker may go, steps a developer writes, saved answers; their words are the owner's |
| REPL | Play the steps of a test and see the values between the phases (`repl.md`) | the first part is in (#196). Tried by eight agents: no difference, in finding faults or mending them (`repl-trial.md`). The rest is paused by the owner until they have tried it and want more (`../internal/decision-repl-paused.md`) |
| What a page has | A test says where a text stands, and what an element has: disabled, an address, a value (`../internal/decision-test-format.md`) | built, 2026-12-29, with the owner's words: as built in that page |
| `// writes:` | A handle says which columns it owns, and the build refuses another writer (`draft_handle-write-ownership.md`) | designed in April |
| Crashes | A crash, and the same request sent again | next |
| Worker endings | `check` tries each way a worker can end | built |
| Random requests that go further | They are sent by people who may do the thing, stand at the moments the rows hold, and begin from the tests. Of 16 planted mistakes it finds 5, where today finds 4, and by most seeds and not by luck; the gap `time-passes` closes (`random-requests.md`) | designed and measured. A crawl that presses buttons like a person was tried beside it and lost, 0 of 16 to 4: not to be built (`../internal/decision-rejected-checks.md`) |
| Links and pages | `check` follows the links of each page it gets, names a dead one, and reports a page whose script fails. Nothing to write. Pressing buttons at random waits until experiment 2 shows a need (`page-tests.md`, section 5) | designed; before experiment 3 |
| Rule breaker | Leaves out each condition and names those no test noticed. Measured on the booking application: it would name 12 of the 36 faults that got through, 6 with a test one can write today, on a list of 139 lines | after the gaps above; its cheapest part only |
| Database's floor | The nine promises without which nothing else holds, each with its test and its break (`database-guarantees.md`, steps 1 to 3) | designed |
| Ordinary JavaScript | The build accepts it, and refuses a mistake that stands behind it (`mvp-2.md`, "The build's structure") | regular expressions: building |
| Slow queries named | `audit.txt` says how each query finds its rows: `reads all of orders`, `finds by products.id`. The same on every machine, and never a failure | done (#186) |

**Experiment 3: the same repair application**, with the faults that
survived stage 2 kept in a copy. Does `check` find by itself what the
attackers had to find by hand?

With it, the **Next.js comparison**: the repair application's brief, built
on both, for the numbers the landing page wants. The same specialist
agents read both: is an application in our parts easier to judge
(`mvp-2.md`)? And speed under real use: which of the two tells its
developer of a slow page before a visitor does?

## Stage 4. What was missing

Only what the first three experiments showed.

And one thing known already: **the rows and the files compared**
(`files-for-good.md`, step 4): `kissly pack verify` says which rows name a file
that is gone, and which files no row names. Before experiment 4.

Four things come before the first real server (owner, 2026-12-28; the first
three are ranked in stage 1 and begun):

- **The name.** Done (#191, #192): the command, the package and the
  documents say Kissly, and `tidy` refuses the old name. The core has a name of
  its own, as TigerBeetle's `vsr` has: **DOTS**, the Deterministic, Ordered,
  Transactional Server (it was DTE until 2026-12-30; the folder `src/dte` is still
  to be renamed, in one change when no branch is open): it does not run the application's code, as node does, but asks it for
  decisions. The rest of the inside, a project's folder, the tables and the
  cookie carry plain words and never the product's name, so that another rename
  is one run (`src/scripts/rename_product.py`).
- **Fresh machines.** Someone who has only the guide installs Kissly on a
  machine that never saw it, and puts a site live on another: small memory, a
  second version with a changed table, a bad version and the way back, a
  reboot, a kill in the middle of saves, a full disk, a backup restored on a
  new machine. The first round is done, and what it found is being mended
  (`fresh-machines.md`); the last one has to pass with nothing asked, before
  experiment 4.

- **The command line and its help.** Someone who has never seen Kissly knows
  what to type next: few commands, names a person guesses, a help that fits one
  screen and is ordered by what they are doing, an example for each command.
  The words are accepted by the owner, 2026-12-28; tried in the last round on
  fresh machines.

- **A benchmark of one's own application.** A baseline, and a guard against
  getting slower. The benchmark is a program of the developer's, in the
  language they write already; Kissly runs it against an earlier version of
  the application and this one, in turn on the same machine, and compares.
  No file format of ours for it (owner, 2026-12-28). The first design had one,
  so the command is to be designed again, smaller.

To be decided there: **a crawl on real data**. `check` runs on rows that are
made up, and pages break on real ones. Before an update, the new version opens
every page on a copy of the site's data; and an agent looks at one page, as one
person, with no browser. It opens and follows links and never presses a button,
as one could charge a card. It is not the crawl that pressed buttons, which
was tried and dropped (`../internal/decision-rejected-checks.md`). A command comes only if experiment 4 shows
pages that `check` called right, and its words go to the owner first.

**Experiment 4: the owner's own application**, on a real server. Does it
hold up in real use?

## The end

**Someone else** runs it on their own computer.

Before that, **problem reports by hand** (`problem-reports.md`; owner,
2026-12-28): one command shows what a failure would send us, and sends it after
a yes.

## After the first outside person

Moved here by the owner, 2026-12-27: the experiments may change the
syntax, and each change would have to be made in every language.

| Name | What it gives | State |
|---|---|---|
| Problem reports, streamed | Where people get stuck, in development and on live sites, with their consent and never their data (`problem-reports.md`) | planned |
| One durable thing | **Closes the one storage gap: the server's own log records every save and is never shortened, so a busy site's disk fills in the end, and each start reads all of it.** The database becomes all there is to keep, and that log goes (`one-durable-thing.md`, with the sizes) | designed |
| Lost answers | Work that was sent and never heard of again. Until then an application needs a cron that asks again, as "Ask, don't trust" has | designed |
| Status | What the server is doing now, and a health address (`repl-and-status.md`) | designed |
| The only writer | No other program can write to a site's database while its server runs, so that no change goes round the rules: the server takes SQLite's one write lock at its start and keeps it. Others still read, and a backup works. Not on development data. Not stopped: a write while the server is off, or somebody who replaces the file. To be tried small first, with saves measured before and after (owner, 2026-12-29). Today a second server is refused, and another program's write is noticed and not refused | an idea |
| A site code can drive | An answer for code, a command line and an MCP server made from the actions that are there (`driven-by-code.md`) | the owner's goal; not designed, and when is theirs to say |
| When a save is saved | The answer comes after the disk has it. Until then a power cut can take the last seconds; a killed server loses nothing. Speed is measured before and after, and the owner sees it first | designed, twice reviewed; not built (`when-a-save-is-saved.md`) |
| One core | A server of one core answered 656 requests a second, where Express did 14,300 (`mvp-2.md`, "One core"). The small mend for one core alone is built; the whole design was taken up on 2026-12-29, as behind Caddy on two cores it costs a third (`one-core.md`) | building |
| Audit trail | Who changed what | to be designed |
| Maybe | The developer names what must be tried | decided |
| Help in the editor | Kissly's errors shown in the editor on a save; a language server only if it is still wanted then (`editor-help.md`) | meant, and **not a priority**: it helps whoever writes code by hand, which is rare (owner, 2026-12-30) |

An experiment that shows one of these is needed moves it to stage 4.

## Without a place in the order

- **Trial: Kissly as a small part of a much larger application** (owner,
  2026-12-31). Not begun. The large application is already there, in another
  language with its own database and its own sign-in, and stays in charge.
  **The rule: Kissly is a small integration beside it and never engulfs it.**
  No screen, table or sign-in of the large application moves into Kissly, and
  taking Kissly out again leaves the large application working.
  - **The trial**: an item arrives from the large application; a worker asks an
    AI for a draft answer; a person approves or rejects it on a live page; the
    result is written back.
  - **What it must answer**: how an item gets in, and what happens when it comes
    twice; whose copy is right when both hold the same data; how a person
    already signed in there is known here; how little the large application has
    to change; and what each side shows when the write back fails or its answer
    is lost. Our all-or-nothing save ends at our own database.
  - **It fails if** the large application has to be rewritten, or its database
    handed over, for the small part to work. What is missing is written down as
    a gap, and nothing is built for it before the trial shows the need.
- **Kept, and waiting for an application that needs them**
  (`ideas-kept-and-dropped.md`): `pack.info`, a stored file's size and kind;
  a mark for a part of a page that an update leaves alone.
- **A level for the agent file** (owner, 2026-12-29): built. The person says
  how much time and money to trade for correctness, and a project's `AGENTS.md`
  asks for that much. Before, every project was asked for the whole loop.
  - **Sketch**, to try an idea: built fast, the build's own checks, almost no
    tests. **Growing**, the first real users: the rules written down, a test for
    each. **Serious**, money or people depend on it: readers, and attacks on
    every feature until one finds nothing costly, at most five.
  - **Where it is**: one word near the top of `AGENTS.md`, with a history under
    it. `kissly new` leaves it `not chosen` and says so; the agent asks, in the
    words of `../guide/level-choosing.md`. With nobody to ask it works as
    Growing, and says so first.
  - **Money and signing in keep some care at every level**
    (`../guide/level-floor.md`). A person may leave out its tests and its
    attack, never the rest.
  - **Going up has a step of its own**: the rules nobody wrote are written from
    the code and tested, and for Serious it is then attacked
    (`../guide/level-going-up.md`).

  Left: the costs, which the pages say are rough or not measured. Experiment 2
  runs its first requests as a sketch and then goes up: what does each level
  cost against a sketch, what do a round of readers and an attack cost, what
  did the speed save, and what did going up cost later?
- **More help with change**: eight ideas from the real mistakes, ranked
  (`help-with-change.md`). Looked into and not built: input limits (`../internal/decision-new-primitives.md`),
  a state's values (`../internal/decision-rejected-checks.md`), marked copies. First of what is left: a worker
  in flight when its reason goes, and the sides of an `OR` that no test reached.
- **Our own practice** (`our-own-practice.md`; owner, 2026-12-28): what we ask of
  applications, asked of Kissly itself, and a short agent file in place of
  34,000 words. Most of it just before the first outside person.
- **Inputs that broke something are kept** (owner, 2026-12-30): the input itself,
  as a test that always runs, where a fuzzer found a real fault; seeds for the rest.
  The steps are in `our-own-practice.md`, "Inputs worth keeping". Not begun.
- **The DOTS paper** (owner, 2026-12-28; first draft 2026-12-30, `../internal/dots.md`):
  the server published under its own
  name: what it is, what it guarantees, what it does not, who came before
  and what is different, with the experiments' numbers. Written after the
  experiments. First the others are read properly (Convex, SpacetimeDB,
  Temporal, Restate, DBOS, VoltDB), as the claim is "our engine, this
  combination" and never "the first deterministic engine".

- **An API that does not churn, as SQLite's** (owner, 2026-12-28: "I do plan to
  be like SQLite on API churn"). Until the first outside person the experiments
  may still change words; from then on an application, its database, its
  tests and its start command go on working with every later version. What
  holds it: applications of each earlier version kept, built and checked
  with every new one. To be settled before that person starts: which parts
  are promised (handlers, tests, the command, the files on disk), and what is not.
  The numbers that say it, 0.1.0 with that person and 1.0.0 later: `versions.md`.
- **Ideas from Blood**, a new language with our aim
  (`../internal/ideas-from-blood.md`): first, that `check` does not play a
  test whose result cannot have changed. Proposed, nothing ruled.
- Two more recipes: forms, lists.
- Live on an element in place of a whole page (`live-element.md`): parked;
  to be settled, or said to be unsettled, before anyone outside starts.
- A promise for speed: each merge that touches the server is measured.
- `check` that goes on until it is stopped: open, how to ask for it.

## Denied

Asked for, looked at, and not to be built. Not proposed again without something
new to say.

| What | Why | Instead |
|---|---|---|
| **Live updates by row**: a live page follows the rows it shows, and not their tables (owner, 2026-12-30) | A page can already follow one part alone, at once or on a timer. The gain left is small, and a mistake would show old data with nothing said | A live action for the part: [Update one part of a page](../guide/update-one-part.md). On a timer, where more than 64 pages are open at once: the same action without `// live`. The reasons in full: [`live-1000.md`](live-1000.md), "Not planned" |
| **What touches what, on the command line**, sketched as `kissly touches` (owner, 2026-12-31) | Tried on changes to a shop of 158 files: an agent with `grep` alone found all eight mistakes, so the command had nothing to add. An action is one small file with its SQL written out in it. A much larger application was not tried | `reads` lines in `audit.txt`, beside `writes`: `grep "^reads.*orders.status" audit.txt`. The trial, and what it does not show: [`../internal/decision-rejected-checks.md`](../internal/decision-rejected-checks.md), "What the trial said" |

## Done

| Name | What it gave |
|---|---|
| Chaining actions | The first recipe |
| Saves kept | Folder, lock, backup, restore (`../internal/decision-database.md`) |
| Written tests, the auditor's list | `../internal/decision-test-format.md`, `check.md` |
| Attack and fix | Three turns on the booking application: 14 of 14 mended, then 8 of 9, then 9 of 9 |
| Interface trial | A table, a board, a drawing: no new primitive needed |

Put aside: saves in order (`../internal/decision-order-and-repeats.md`), which cost more than it
gave.

## MVP 3.0

It begins with **the four contracts** (owner, 2026-12-28): not a new
adapter, but one place for what each side must keep, so that Kissly stays right
as it grows. Each is the same thing three times: a list of rules, for each rule
the tests that hold it, and a deliberate break that a test must catch. A rule
with no test is shown as open.

| Name | What it gives | State |
|---|---|---|
| The readers' contract | What the build must accept and must refuse in handler code and SQL, one reader for each language (`mvp-2.md`, "The build's structure") | designed |
| The database's contract | The rest of the 35 promises, SQLite's part set apart (`database-guarantees.md`) | begun |
| The language's contract | How its process starts, answers and ends, and the bytes it sends (`multi-language-adapters.md`), and how each is developed and tested (`adapter-kit.md`); held against TypeScript | designed |
| The client's contract | What the page's side must keep, each with its test: an answer is whole, an older answer never covers a newer, a value is never read as markup. And where the server still speaks browser, written down (`../internal/decision-page-runner.md`) | the split is written; its list is not begun |
| Shared core, then Rust | One core under every language, then the second one, held to the contracts | Rust stopped, until the owner says |

Two parts do not wait (stage 3), as the first outside person meets them in 2.0:

- the floor of the database's promises: "saved" is said only of what was
  saved, and a saved thing survives a killed server;
- ordinary JavaScript the build misreads, and the mistakes it hides.

And one small thing keeps the client's side from growing together with the
server's until then: `tidy` holds a list of the server's files that know HTML or
the browser. A file that is not on it may not begin to; the list only shrinks.

Then:

| Name | What it gives | State |
|---|---|---|
| Client adapters | The page's side set apart from the server, as the database's and the languages' are, so that a client other than our browser engine can be driven by what the server sends; which one is not decided (`../internal/decision-page-runner.md`) | moved here by the owner, 2026-12-27 |

Until then the rule that keeps it possible stands: the server sends what
the page is to do, and the client decides nothing about the application.

## After the MVP, or put off by the owner

Teams that own tables: `// writes:` for a team in place of a handle. Plugins:
whole features, copied into a project and its own code from then on
(`plugins.md`). A database without SQL. Types. Escaping in
TypeScript. Forms without JavaScript. macOS. A license, the README, the
first release and its install. The framework's own fuzzing round the clock.
