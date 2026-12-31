# What we measure of Kissly itself

From the owner's questions, 2026-12-30: which other pieces are to be measured, how
TigerBeetle does it, and how it is kept from slowing the checks of a change.

**The gap that matters: our dashboard does not measure what a user runs.** Its
requests a second are of the shop in Zig, whose actions run inside the server. An
application in TypeScript goes through Node and the sidecar bridge, and that is
measured by hand only: last on 2026-12-25, over 300 commits ago
(`../internal/throughput-log.md`).

## What TigerBeetle does

- **Seventeen numbers for each change that reaches main**: requests a second and
  the slowest batch and query of one run of their own `benchmark` command, memory,
  the size of the data, the time to start and to build, the length of the log, and how
  long their CI took.
- **One job, beside the others.** Each number is taken once. Nothing is run again
  to make it steadier.
- **No change is refused for its speed.** A person looks at the dashboard, and
  before a release that is a written step. A service outside, Nyrkiö, looks for
  the commit where a line moves; ours sends to it too, and each time we
  looked it did not answer (all 21 uploads of 2026-12-29 and 30).
- **Small benchmarks run in the ordinary tests with tiny inputs**, only to
  prove that they still work. Real figures are taken by hand. Their harness says
  that finding a slowdown by itself is not its purpose.

(Their devhub.zig on main, read 2026-12-30; the rest from our copy of 2026-02-21.)

## What we add, in this order

- [ ] 1. **A whole TypeScript application: reads, saves and the mix.** By `kissly
  benchmark` on the example, once that command is finished: one run, no
  comparison, its three figures kept. It is what TigerBeetle does with theirs, and
  it tries the command on every change. Where it does not reach:
  - It holds two versions of an application on one Kissly. Two versions of
    Kissly under one application are held by `scripts -- compare`, which today asks
    for one page only. It takes the same reads, saves and mix.
  - A fault in the command would hide a slowdown from us and from users alike.
    Before a release its figures are held against another load program once.
  - `at least` figures are kept as such, and never drawn as a peak.
  - **A page of 2, 16 and 100 KB beside them** (owner's question, 2026-12-31). What
    is done to every byte of a page (the search for control characters, twice; the
    checksum, twice; the copies) shows only as pages grow. The search was mended in
    #204, a 16 KB page 47% faster, and no kept number would show it come back.
    The search itself, 16 KB, is timed beside the bridge's parts.
- [ ] 2. **The steps of a save**: the wait for its turn, the SQL, the write to
  disk. `kissly benchmark` sees a whole action and not these. The server's tracer
  has spans for its stages: use them before anything new is made.
- [ ] 3. **The time to start again** as the log grows.
- [ ] 4. **Memory**: at rest, for each connection, for each open live page.
- [ ] 6. **The developer's wait**: from saving a file to seeing it, and how long
  `check` takes.

5, the time from a save until every open page has it, belongs to the work on live
pages and is a step of `live-1000.md`.

1 and 2 follow the bridge's parts, which are being built now. 3, 4 and 6 come
before the first outside person. Not added: how fast a worker runs, which is the
speed of the service it calls.

## The history, and who watches it

Our history goes back to 2026-04-23: 282 changes, about twenty numbers each, 390 KB.
It is kept for good. **What is missing is that anybody watches it.**

One reading says little. Over the last 40 changes, the tenth part's edges:

| Number | Low to high |
|---|---|
| Size of the program | 1.04 times |
| The bridge's old checksum, 4 KB | 1.6 times |
| Checking a cookie | 2.2 times |
| Finding the route | 3.2 times |
| Requests a second | 2.3 times |

- [ ] A script holds the middle of the newest changes against the middle of those
  before, and names a number that moved and the first change it shows in. Three
  numbers are watched and the others only kept. It runs on main, refuses nothing, and writes on the dashboard. A slow drift, which no
  comparison of two neighbours sees, is what it is for.
- [ ] The service outside is dropped if it stays silent: each try costs about two
  minutes.

## How it is kept from choking the checks

- **One job of its own, beside the others, never the longest.** On 2026-12-30 it
  took 9 to 15 minutes, and the longest job 22 to 27. Its limit is 15: a new
  number that would pass it takes the place of another, or is taken on main only.
- **Nothing for the quick checks on a person's machine** but a run with tiny inputs.
- **The length of the whole CI is a number too**, as TigerBeetle has it. We left
  that one out when we copied; it comes back.
- **What may refuse a change:**
  - Memory and sizes: a fixed limit, as they hardly vary.
  - Time, on GitHub's machines: never. Old and new in turn there say what they
    find and refuse nothing (both advisers, 2026-12-30).
  - Time, on a rented machine, for a change on the path of a request: a loss that
    repeats. Unclear is measured again, never passed.
  - Instructions counted at a fixed load, once we know how steady they are.
  - Requests a second and the disk: never. The same code gave 3,000 to 24,000 on
    GitHub's machines.
- **Two bases, not one**: the version before, and a fixed old one. Held against
  yesterday only, many small losses pass one at a time.
- **Figures to trust**: the whole application on a rented machine before each
  release, for well under a dollar.

## Three places, never mixed (owner, 2026-12-31)

- **A developer's machine** says whether something is correct, never how fast it is.
  Its processors, its Linux and what else runs on it are not production's.
- **A rented machine of production's own plan** gives every speed that is quoted or
  decides something. A cloud's "2 cores" are often one core with two threads: say which.
- **The live site** is the last check after a deploy.

A figure carries its machine, its build and what was full. Old and new take turns on one
machine; two days or two machines are never compared. What is expected is written down
before the run. Code about waiting, threads or shared memory is also run on two threads
of one core and on one processor before it is merged.
