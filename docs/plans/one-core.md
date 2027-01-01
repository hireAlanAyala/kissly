# How Kissly's two processes should wait for each other

**31 December 2026: put off until after 4 January. Nothing below but the yield on one
processor is built: on two processors no way of sleeping was found that loses nothing
(`../internal/experiments.md`). What follows is as it was on 29 December.**

**How it stood on 29 December 2026:** taken up again after the comparison behind Caddy; before that it was put off until after the first outside people. The line above is the newer one. **The cause is shown; the design is prototyped and measured only roughly. Each claim below is marked SHOWN (measured here) or REASONED (not measured).**

One small part does not wait: on a machine of one processor alone, each process
gives it up after a look that found nothing (the "yield" row below). Built
2026-12-28: `src/dte/processor.zig`. The rest of this page is what is being built.

**New on 2026-12-29: this may decide the ordinary case too, not only one core.**
On a rented server with two processors and Caddy on it, as our guide tells
people to run a site, Kissly served about a third less than Fastify at
everything, saves included (4,530 against 6,820 requests a second on the mix).
With nothing in front it is 22,300 against 24,100, and ahead at saves (14,400
against 10,600). At 100 requests a second it keeps a whole processor busy, where
the others use a twelfth of one. The likely cause is the looking described
here: a third busy program on two processors takes turns with two that only
look. **Shown the same day: it is the cause.** Always sleeping gave 32 to 46% more
behind Caddy and closed 91% of the gap on the mix. With nothing in front it
loses 14 to 41%. The prototype's own rule for choosing loses about 5% there and
closes only a third of the gap behind Caddy: its signs cannot tell the two cases
apart. No variant is right in both yet.

## The next experiment: check once, then sleep only when somebody wants the processor (owner, 2026-12-31)

**On one processor, today's code is 6 to 9% faster than sleeping when it is
alone, and 1.7 to 3.9 times slower beside a busy program. One small experiment
looks for both gains. Nothing is built before it.** After 4 January, beside the
question for two processors.

Measured 2026-12-31 on a rented machine with one processor, the example shop,
load from another machine, 5 rounds, requests a second:

| | Today | Sleep at once |
|---|---|---|
| Alone, pages | 12,066 | 11,056 |
| Alone, saves | 6,553 | 6,142 |
| Beside a backup, pages | 3,790 | 6,398 |
| Beside a backup, saves | 1,043 | 3,187 |
| Beside a backup at `nice 19`, pages | 11,715 | 11,058 |

At 100 requests a second Node takes 0.90 of the processor today, and 0.03 when
it sleeps.

- **The question:** give the processor up once after an empty look, and sleep
  only when it did not come straight back. Does that keep both?
- **Compared:** today, sleeping at once, and this, in the same situations.
- **What follows, settled before it runs.** Alone at most 2% slower than today,
  and beside a busy program nearly as fast as sleeping: build it. Anything else:
  sleep on one processor, take the 6 to 9% alone, and stop there.
- One round.

Until then a site on one processor runs its backups at `nice 19`: it keeps 97%
of its pages.

## The cause

**On one core neither process ever gives the processor up, so a request moves from one to the other only when Linux takes the processor away, every 1 to 3 ms.** Both look at shared memory in a loop while a request is in flight; neither sleeps.

- SHOWN. One core, mix, unchanged code: the server ran 211 turns a second of 2.4 ms, node 400 of 1.2 ms; each was on the processor half the time and waiting for it the other half; neither slept (0 to 1 voluntary switches a second). 771 requests a second is 3.7 a server turn, and the build has 4 slots: **speed = slots x turns**. Saves go one at a time: 212 a second.
- SHOWN. 1,230 µs of processor a request on one core against about 50 on two: over nine tenths of the core is looking.
- SHOWN by changing only the waiting: sleep instead of look and one core does 15,000 to 21,000 a second (table).
- SHOWN. The same looking is the light-load cost: at 4,000 a second on two cores, 313 µs a request; with sleeping, about 100.
- NOT SHOWN: that the 0.3 s pauses under a plain cpuset are this (both placed on one processor). Unchanged code gave 99th percentiles of 67 to 237 ms at 4,000 saves a second here and the sleeping variants 5 to 8 ms, but this machine was too busy to say why.
- Ruled out as the cause: the disk, SQLite, node's 1 ms idle timer (never reached under load).
- The code's comments say a wake "adds per-request syscall cost that busy-poll avoids" and "any threshold that helps 1-core hurts 2-core". SHOWN true of a wake sent every time and of a fixed look-then-sleep time (b0, b50, b200 below). Not true of a wake sent only when the other side has said it sleeps.

## The numbers (this machine, not final)

Requests a second at saturation, median [least-most] of n rounds; then, at the fixed rate, processor a request and the median answer time. taskset, 64 connections, variants in turn. **The machine was shared and busy (load 15 to 60): differences under about 20% mean nothing.** Totals exact in every run counted. Raw: `bench/raw/` (`void/` was thrown out: disk stalls and load).

| Variant | 1 core mix | 1 core saves | 2 cores mix | 2 cores saves | 2 threads of 1 core, mix | CPU at 4,000/s, 2 cores | median at 4,000/s |
|---|---|---|---|---|---|---|---|
| unchanged | 790 [763-842] n=6 | 212 n=3 | 36,500 [31,800-41,600] n=5 | 30,200 n=3 | 28,200 n=1 | 313 µs | 0.08 ms |
| yield after an empty look | 19,100 [12,900-22,000] n=6 | 24,400 n=3 | 39,800 [32,500-44,700] n=5 | 29,300 [24,800-34,700] n=3 | 28,300 | 304 µs | 0.08 ms |
| sleep at once, always (b0) | 16,400 [13,900-19,500] n=6 | 16,900 n=3 | 19,000 [17,000-23,800] n=5 | 17,900 n=3 | 23,400 | 99 µs | 0.10 ms |
| look 50 µs, then sleep (b50) | 13,200 n=3 | | 12,100 n=1 | | | | |
| look 200 µs, then sleep (b200) | 7,300 n=3 | | 20,800 n=1 | | | | |
| process decides by its busy share (duty) | 24,200 n=2 | 24,800 n=2 | 37,900 [30,800-44,600] n=4 | 27,100 [25,900-28,300] n=2 | | 106 µs | 0.10 ms |
| **the design (auto)** | 19,600 / 21,400 n=2 | 18,100 n=1 | 34,900 / 35,000 n=2 | 30,700 n=1 | 27,400 | 89-125 µs | 0.09-0.15 ms |

One core at 300 a second: unchanged 3,300 µs a request, median 5.8 ms; the design 340 to 370 µs, 0.35 to 0.39 ms; yield still 3,290 µs. Idle: unchanged 0.02 to 0.04 of a core, sleeping variants 0.01. (This machine slows its processors at low load, so every low-rate µs figure is inflated; compare rows, not with REPORT.md.)

A wake costs, one hand-off on one core: futex 1.2 µs, eventfd 1.2, a byte on a Unix socket 1.8, sched_yield 0.4 (`bench/pingpong.c`).

## The design I would build

**Sleep by default; look without sleeping only while the server sees that it is busy and that looking pays. A side that sleeps says so in shared memory first, and the other wakes it with a frame on the control socket.**

The rule both sides follow (the protocol):
1. Before sleeping: store your `waiting` word 1, look at every slot once more, and only then sleep, on the socket, with a bound (server: the tick, 10 ms; process: 100 ms). On waking store 0 and look.
2. After handing work over (server: `assignment`; process: `done`, `turn`): load the other side's `waiting` word; if set, write one WAKE frame on the socket. Stores and loads sequentially consistent, as rule H's. Either the sleeper sees the work or the waker sees the word.
3. A process that finds no CALL reads the server's `patience` word: 0, sleep at once; else keep looking that long after its last CALL.

The server alone decides busy or not, once a tick (a pure state machine in its own file, as `cron.zig`): busy when 3 of 4 answers of the tick were taken with more work lined up (another CALL out, or a request waiting for a slot or the turn), until under 1 in 4 are, never under 8 answers a tick; and only while looking pays: 3 of 4 of its waits ended by an answer within 200 µs, not by its sleep. A tick that fails that is not busy, and busy is tried again after 2, 4 ... 128 ticks. Busy: `patience` = 10 ms and the server looks, exactly today's path. Not busy: `patience` = 0 and both sleep at once.

Why a socket and not a futex (REASONED, but for the cost above): both sides already wait in an event loop on descriptors (io_uring, libuv); the socket's close wakes the sleeper when the other dies; every language can do it; io_uring's futex wait needs Linux 6.7, and Debian 12 has 6.1. No yield in the design: SHOWN here that with other programs on the same processors a yield hands them the processor (a yielding variant fell to 16,700 where unchanged did 43,300 in the same round).

## What it risks on two cores

- REASONED: while busy the path is today's (same loops, no system call added), plus a few counters a tick. SHOWN only roughly: 34,900 and 35,000 against 33,800 and 30,500 unchanged in the same rounds; saves 30,700 against 28,700. **Two or three rounds on a noisy machine cannot show "not 3%".**
- The real risk is being judged not busy at saturation: then speed halves (b0 row). The "more work lined up" test is meant to be independent of machine speed; the thresholds (3/4, 1/4, 8, 200 µs) are first guesses.
- The median answer at modest rates rises by two wake-ups (0.08 to 0.10-0.15 ms here) for a third of the processor. A client with one connection asking in turn is never "lined up", so it pays this on every request (REASONED, not measured).
- A processor limit (Docker `--cpus`) was not measured.

## How it fails, and why it cannot hang

- SHOWN (prototype, lost wakes injected): every second wake lost: all answered, totals exact, median 88 ms. Every wake lost: still all answered, at the bounds' pace. A lost or late wake costs at most one bound; a false wake costs one look.
- SHOWN: the sleeping process killed: the next request gets the failure page in 14 ms and a new process is started. The process frozen: the request is answered at the CALL's 5 s limit. The server killed: the process exits.
- Also seen: a new connection waits for the next tick to be accepted (up to 10 ms), in unchanged code too.
- To build: each side counts work it found by its bound and not by a wake; a test run asserts both counts 0.

## Not designed yet

Where each process's `waiting` word lives when there are several processes (the region's header is read-only to them); the worker region (same rule, `patience` 0, which would end the six worker processes' 1 ms and 5 ms looks); SimIO's wake operation.

## Tests, and the break each must catch

- The busy decision: unit tests and a fuzzer against a model. Breaks: never leaves busy; retry does not double.
- Simulation: the simulated sidecar sleeps at random; wakes dropped, late, doubled, false; a process dies while the server waits. Every request ends within a bound of ticks; same seed, same trace. Breaks: drop the look after storing `waiting`; send the wake before the publish; wake the wrong process.
- Two threads under ThreadSanitizer (in `src/handoff_tsan_test.zig`): the store-then-look order, either side swapped must fail.
- TypeScript, with a test that plays the server: woken, it answers; not woken, it answers by the bound and counts it; `waiting` set, one WAKE a poll; socket closed, it exits.
- `test-project` held to one processor: a floor on requests a second, and an idle server under 1% of a core.

## First step, and the order

1. On a rented machine, before any building: apply the patch, run `KISSLY_WAIT=auto` against unchanged code as REPORT.md did (two cores, 5 rounds, the three workloads, 99.9th percentiles), one core, a rate sweep 500 to 24,000 a second with even and random arrivals, 1 to 4 connections, plain cpuset, `--cpus=1`. Build only if two cores hold within 3%.
2. Layout and protocol version: the words, the WAKE frame, vectors, the core, the ThreadSanitizer test (additive).
3. The busy decision as its own file, with its tests (additive).
4. Server and TypeScript adapter together (the one flip), simulation tests.
5. Worker region. Then correct the header of `shm_bus.zig` and decision-shm-1rt-protocol.md.

## Files

In the owner's backed-up folder `kissly-designs`, not in this repository.

`PROTOTYPE-waiting.patch` (sha256 in `.sha256`; on main at #182, `f9f04f3a`; a prototype: environment switches, one process only, words at fixed offsets, never run through the gates or the simulation). `bench/`: `run.sh` (one run), `m.sh`, `go4.sh`, `sum.py`, `build-proto.sh`.
