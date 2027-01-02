# A shorter loop: less waiting for whoever builds with Kissly, and for us

**The next big item, once the work in hand has landed** (owner, 2027-01-02: "We should bundle these
into a plan and make this our next big item once our current work lands finished. This will
accelerate us in development long term"). The work in hand: the compiler in Kissly, linked tables,
the mends of the sidecar bridge.

Why now: the work on the build gives time back in three places at once: building Kissly, building
an application with it, and the checks on GitHub. These five do the same. An agent goes round the
loop of change, check, mend many times in an hour, so a minute there is worth more than anywhere.

**The rule for all of them: faster, and never less sure.** What was skipped is said as skipped,
never as passed. The whole run stays: in CI for an application (`kissly build` runs no test, by an
earlier ruling), and before a landing for us.

## Where the time goes today

From GitHub's own records, 31 December to 2 January, for planning and not to be quoted:

- 49 landing runs: 37 passed, 8 failed, 4 stopped. About 22 minutes when it passed, 25 when it failed.
- Of the 8 that failed, 6 failed on an ARM part, and 4 of them nowhere else.
- The slowest part runs the same 53 project tests twice, for two versions of Node. The first time
  took 950 s, the second 283 s. Most of the difference is likely the compiling that the second
  finds done; to be confirmed.

## The steps, the most gain first

- [ ] **1. Measure, so that each step is judged.** Three numbers, kept for each commit where the
  others are kept (devhub): from a save to the answer of `check` in the example; from a landing's
  start to its end; landings that failed. Small.
- [ ] **2. `check` does not play again what cannot have changed.** The largest gain, for every
  application. Designed: `check-what-changed.md`. A test that passed is kept with a hash of
  everything its run read; while that is the same it is said as `skipped`, never as passed now. The
  random requests stay whole. When it is not certain, every test is played and a line says why.
  Its first four steps change nothing a developer sees and can begin at once, for TypeScript. A
  changed query, a helper file, Zig and Rust wait for the new compiler in users' builds.
  - `skipped` is the word (owner, 2027-01-02), and every safety invariant is asserted and tested:
    "Faster not unsafe". The list is in the design.
  - `check --all` plays everything, and `kissly build` says one line when no whole check of this exact
    code passed here. It stops nothing (owner, 2027-01-02: "Yes to all").
- [ ] **3. Two lines of the guide, and one short file for agents.** A turn is what an agent pays for: in
  eight sessions of agents building on Kissly each turn read about 190,000 tokens again
  (`cli-for-models.md`). So fewer turns, and less read at the start and carried to the end.
  - The guide and the templates say that `check` builds, so `build` is not run before it; and that who
    writes a column is found with `grep` in `audit.txt`, and not by opening every action.
  - Proposed in `agent-reading.md`, which counted our own sessions (reading files gave 57% of what the
    shell returned, Kissly's commands 2%): a list of parts with their sizes at the top of our longest
    pages, made by a program and checked by `tidy`.
  - For us: `CLAUDE.md` is 57 KB and every agent reads it at every start.
    A page of rules, with a link for each subject (`AGENTS.md`, `our-own-practice.md`, "The agent
    file"). Judged by giving the same three tasks to agents with the long file and the short one,
    and comparing what they broke.
  Small to medium.
- [ ] **4. Count our tests again once linked tables are in.** The server is then compiled once and
  not for each project, so most of the 950 s should go. Then share the parts out again by their new
  times. Ask as well whether both versions of Node need all the tests, or one of them only those
  that reach Node. Small.
- [ ] **5. Every command answers in one turn, under a fixed size, with its verdict last**
  (`cli-for-models.md`; owner, 2027-01-02: "what's the future of this if you designed a model driven
  cli", and "Yes to all"). The first problem of each kind whole, every other on a line of its own,
  and what is not printed is counted. Commands gave 9% of what the tools returned, so the saving is
  small; but an agent's tool cuts a long output itself, and may cut the line that mattered. The
  test that holds every command to it comes first. `kissly failures` shows the newest 20 and counts
  the rest by kind, and `failures --all` gives them whole (owner, the same day). Not built: a probe of
  the size, pages, a budget, JSON, a query command. Each is paid for with another turn.
  The rules are written (`../internal/cli-rules.md`; owner, 2027-01-02: "Write this", "And add it to
  todo"). To build, after #293 to #295, which change the same output:
  - [ ] The list of commands, each one that looks or one that changes, and the test that walks it.
  - [ ] The one function that ends every command, and asserts that verdict, counts and exit code agree.
  - [ ] Every command held to the four rules once; what breaks one is mended or named here.
  Counted afterwards (2027-01-02): the shorter texts save under 1% of an agent's cost. They are built
  because they are clearer. A failed test's line keeps what the page answered, and there is no fixed
  size that cuts.
- [x] **6. ARM before the landing: looked at, and not built** (2027-01-02). It would hold each landing
  for about 17 minutes more, to save about 25 in one of eight. What stopped most of them is step 7's.
  Again when a branch waits a long time for its turn anyway.
- [ ] **7. The hunt for rare cases is not part of a landing.** Two landings on 2 January stopped at a
  seed that a new random test met for the first time there; each time the test's own generator was
  wrong, not the product. TigerBeetle runs each fuzzer before a merge for a short time with one fixed
  seed (`main_smoke` in its `src/fuzz_tests.zig`: 123), and hunts with new seeds on other machines.
  Its small random unit tests take a new seed each run, as ours do. So:
  - a random test that makes many whole cases is a fuzzer (`fuzz_tests.zig`, `cfo.zig`): the fixed
    seed in the landing, new ones in the nightly run, which says the seed and the commit;
  - a seed that failed is kept beside its test and always tried again;
  - a new random test is run with 200 seeds before it is committed (the rule since that day).
  Small to medium.
- [ ] **8. Ask Snag what to build next.** 131 things that went wrong are recorded in 30 days and none
  has been sorted by what would have prevented it. Sort them, and let the largest group name the next
  check. Medium; the reading waits for the owner's date, Wednesday 6 January, 1 PM.

Measuring saves nothing itself and is first because nothing else can be judged without it. Then by
gain, the most first (owner, 2027-01-02: "can we order the work in most gain to least?"): who gains,
how often, and how much each time. An estimate until step 1's numbers are there. Step 4 needs linked
tables on main; no other step waits for one before it.

## Afterwards: the owner recalibrates

- [ ] OWNER, 2027-01-02: "add a step for me recalibrate after". When the steps above are done, or stop
  paying, the work stops here. What the owner is given, and what waits for the order: `roadmap.md`,
  "The order".

## Done when

The three numbers of step 1 are lower, and no fault reached main that the old way would have stopped.
