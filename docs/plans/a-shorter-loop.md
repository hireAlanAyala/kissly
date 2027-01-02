# A shorter loop: less waiting for whoever builds with Kissly, and for us

**The next big item, once the work in hand has landed** (owner, 2027-01-02: "We should bundle these
into a plan and make this our next big item once our current work lands finished. This will
accelerate us in development long term"). The work in hand: the compiler in Kissly, linked tables,
the mends of the sidecar bridge.

Why now: the work on the build gives time back in three places at once: building Kissly, building
an application with it, and the checks on GitHub. These five do the same. An agent goes round the
loop of change, check, mend many times in an hour, so a minute there is worth more than anywhere.

**The rule for all of them: faster, and never less sure.** What was skipped is said as skipped,
never as passed. The whole run stays where it stands today: before a deploy, and before a landing.

## Where the time goes today

From GitHub's own records, 31 December to 2 January, for planning and not to be quoted:

- 49 landing runs: 37 passed, 8 failed, 4 stopped. About 22 minutes when it passed, 25 when it failed.
- Of the 8 that failed, 6 failed on an ARM part, and 4 of them nowhere else.
- The slowest part runs the same 53 project tests twice, for two versions of Node. The first time
  took 950 s, the second 283 s. Most of the difference is likely the compiling that the second
  finds done; to be confirmed.

## The steps, in order

- [ ] **1. Measure, so that each step is judged.** Three numbers, kept for each commit where the
  others are kept (devhub): from a save to the answer of `check` in the example; from a landing's
  start to its end; landings that failed. Small.
- [ ] **2. ARM before the landing.** A branch that is ready runs the ARM parts while it waits for its
  turn, and the landing is not begun before they pass. Small. Should stop about half of today's
  failed landings; a fault by chance still comes through.
- [ ] **3. Count our tests again once linked tables are in.** The server is then compiled once and
  not for each project, so most of the 950 s should go. Then share the parts out again by their new
  times. Ask as well whether both versions of Node need all the tests, or one of them only those
  that reach Node. Small.
- [ ] **4. One short file for agents.** `CLAUDE.md` is 57 KB and every agent reads it at every start.
  A page of rules, with a link for each subject (`AGENTS.md`, `our-own-practice.md`, "The agent
  file"). Judged by giving the same three tasks to agents with the long file and the short one, and
  comparing what they broke. Small to medium.
- [ ] **5. `check` runs only what a change can reach.** The largest gain, for every application.
  The build's facts name each action, its queries and the tables they read and write. A change to one
  action reaches its own tests and every random request that meets it in a table. Needs a design
  first:
  - what counts as a change: an action, a file it imports, the schema, a package, Kissly itself; when
    it is not certain, everything runs;
  - actions meet in the tables, so "the action's own tests" is not enough;
  - the proof: with many planted faults, the short run finds every fault in the changed action that the
    whole run finds. A miss is a fault of the design, and not a price paid for speed;
  - the last line says what was not run, and `kissly build` for a deploy runs all.
  Waits for users' builds to go through the new compiler: it has the facts. Large.
- [ ] **6. Ask Snag what to build next.** 131 things that went wrong are recorded in 30 days and none
  has been sorted by what would have prevented it. Sort them, and let the largest group name the next
  check. Medium; the reading waits for the owner's date, Wednesday 6 January, 1 PM.

Steps 1 to 4 do not wait for each other. 5 is the one to design with care.

## Done when

The three numbers of step 1 are lower, and no fault reached main that the old way would have stopped.
