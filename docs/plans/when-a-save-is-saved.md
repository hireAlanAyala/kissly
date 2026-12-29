# When the server may say "saved"

## Picking this up again

- **Why it stopped** (owner, 2026-12-28): only a machine that loses its power
  loses a save, and the last seconds at most; few of the first people will
  meet it, and what they tell us is wanted early. Nothing in the design was
  found to be impossible.
- **When to go on:** before somebody runs a business on Kissly, and before
  a site of ours takes payments. Sooner, when anyone reports a lost save.
- **What stands until then:** the guide says it
  (`../guide/on-the-internet.md`, "What it does not give you"). A server
  that is killed loses nothing.
- **What is open:** the fault at a start, which could damage a database and
  must be reproduced first; what it costs on a good disk; whether a page
  waits too. The last two are the owner's choice, with numbers.
- **What not to do:** build it without the numbers. A loss of speed is not
  accepted unseen.
- **How to begin:** "The first step", at the end of this page. The first step
  needs no rented machine and no decision.
- **Where the rest is:** both prototypes as patches on main at #182 (`f9f04f3a`), the
  measuring scripts, the raw results and one adviser's review are in the
  owner's backed-up folder `kissly-designs`, and not in this repository.

**State, 2026-12-28: deferred by the owner until after the first outside users. Nothing is built.** This file is
written to be picked up cold. The first version, before two advisers reviewed it, is `DESIGN-1.md`. Every claim
below is marked **[measured]**, **[read]** (checked in the source) or **[reasoned]** (argued, never shown).

**The design in one paragraph.** A save is answered once it is on the disk, and the loop does not wait for the disk.
COMMIT stays as it is (SQLite `NORMAL`). The answer is written and held on its connection. One `fdatasync` of
SQLite's `-wal` runs beside the loop through io_uring; when it ends, every answer that could only have seen commits
made before it began is sent. No setting, no timer, no weaker mode. The advisers kept this core and changed eight
things around it; all eight are in the text below and none of them was built or measured.

## What was measured, and where it stops

On the owner's machine only, shared with a dozen builds: 2 cores, ext4 on an encrypted SATA SSD, a 4 KiB `fdatasync`
1 to 3 ms and at times 200 ms. The unchanged server itself ranged from 350 to 10,600 saves a second between runs.
**Ratios only.** 122 runs, alternated, totals exact in all (`measure/`). Two quiet rounds, saturated, a second:

| [measured], prototype 1 | Saves, 1 conn | 8 | 64 | Mix, 64 (10% saves) | A page in that mix, p50 / p99 |
|---|---|---|---|---|---|
| Unchanged | 4,400 | 10,500 | 10,000 | 22,200 | 1.4 / 37 ms |
| `FULL` (every COMMIT waits on the loop) | 180 | 180 | 180 | 2,200 | 22.5 / 169 |
| Saves' answers held, pages at COMMIT | 270 | 2,000 | 4,200 | 20,000 | 1.3 / 43 |
| Every page held too | | | | 3,800 | 8.5 / 89 |

- `FULL` is out: one save per sync, and pages ten times slower. [measured]
- Holding only the saves' answers leaves pages and the mix as they were; saves alone fall to about 40% at 64
  connections here, because a client asks again only when answered. [measured, on a slow and noisy disk]
- **Not measured at all:** a rented machine, one core, the slowest 1% at a fixed rate (disk stalls here hit every
  variant), pages held by table, the checkpoint's pause. The estimate "15,000 of 17,600 saves a second at a 0.25 ms
  sync" in `DESIGN-1.md` is arithmetic. [reasoned]
- **No machine was rented.** The harness for it is ready and was never run: `measure-next/` (control groups, the
  disk's sync time taken during each run, two applications: pages reading the table the saves write, and pages
  reading another), with `PROTOTYPE-2-never-run-not-for-merging.patch`, which compiles and is otherwise unknown.

## The design, as revised

**One save.** (1) Turn, rows, handler, writes, COMMIT: unchanged; the turn goes on at COMMIT. (2) The page is
rendered into the connection's buffer, the slot is let go, the connection is `held`. (3) If no sync is in flight one
begins, and covers the storage's commit counter (`Commits.counter`) as it is **when the sync begins**. (4) When it
ends well, held answers it covers are sent, the workers of those saves may be called, and the next sync begins if
anything waits. The "burst" rule of the first version (one sync for a burst) is left out unless a rented machine
shows a clear gain (point 7).

**Which answers wait, and for what** (points 2 and 3):
- **Every action's answer waits for every commit made up to its own end**, whether it wrote or not. A repeated vote
  that answers "already voted" read a vote that may not be on the disk. The first version's "a save that wrote
  nothing waits for nothing" was wrong. [reasoned; the adviser's case is right]
- **A worker's CALL** waits for the sync that covers the save that asked for it. The server's own log is synced in
  the same step when a save of the group touches a worker; it goes when workers are rows. [reasoned]
- **Pages and stream events: open, between two rules.** (a) They go at COMMIT, as measured above. (b) They wait
  only when a table they read has a commit no sync covers: the statement's table set (`slot.reads`) against
  `Commits.written_at`, both of which exist [read]. Under (b) nobody ever sees what a power cut can take back; its
  cost should be near nothing for pages on other tables and near "every page held" (the 3,800 above) for pages on
  the table being saved, but **that is a guess**. Deciding needs the two mixes of `measure-next/`.

**Checkpoints** (point 4). SQLite's automatic checkpoint runs inside a COMMIT on the loop: it syncs the `-wal`,
copies about 1,000 pages into the database, syncs the database, and its result is thrown away [read]. So "the loop
never waits for the disk" is untrue today and stays untrue unless this changes, and no bound on the loop can see a
sync that the loop itself is standing in. Revised: the automatic checkpoint is turned off; the server asks for one
when the log has grown by 1,000 pages; a second connection on one thread of the adapter's runs it and reports its
result to the loop; a checkpoint that fails, or has not ended after 10 s, stops the server as a failed sync does. In
the simulation it is one more operation that ends after a random number of ticks. Two things are unsolved:
under saves without pause a passive checkpoint may never catch up and the log grows, so the server must at some
size withhold the turn for a moment; and a thread is new to this code. [reasoned; prototype 2 has the thread and
prints how long the loop stands in COMMIT, never run]

**When the disk fails** (points 5 and 6).
- A sync that fails stops the server: after a failure the kernel marks the lost pages clean, and a later sync that
  succeeds proves nothing. Nobody is told "saved", no worker is called. A sync not ended after 10 s (the request
  deadline) stops it too. [reasoned]
- **Stopping:** close the listening socket first, so the port refuses at once, then exit. A process with a sync
  stuck in the kernel may not finish exiting, and would then keep the database's lock; that is the right thing for
  the lock (a second server on a stuck disk would stick too) and it must be said to the operator. **Not known:**
  whether Linux lets a process with a stuck io_uring sync exit at all. To be tried with a suspended device-mapper
  target. [reasoned]
- **Large page buffers:** a held answer over 64 KiB holds one of 8 large buffers [read], and a save whose page finds
  none is refused. Under a slow sync that would refuse saves for no reason of their own. Either one buffer per
  connection (128 of 128 KiB: 16 MB), or a save that needs one waits for its turn until one is free. Not chosen.

**A start, afterwards** (point 1; this replaces the first version's step, which was unsafe).
The fault, as the adviser described it and as the source agrees [read, **not reproduced**]: after a failed sync and
a restart of the process, memory can show a whole `-wal` while the disk has a hole in it. A checkpoint then "syncs"
the log without writing anything, copies pages into the database, and a power cut during or after the copy leaves
new pages in the database beside a log that ends early. That is a damaged database, not a lost save, and the first
version walked into it. The mend proposed: holding the lock and before SQLite opens the database, write the `-wal`'s
own bytes back over themselves and sync the file, then sync the folder (our sync, unlike SQLite's, never syncs a new
`-wal`'s name [read]); only then open and checkpoint; refuse the start if any of it fails. **The fault must be
reproduced before the mend is trusted**: memory and disk modelled apart, or a device-mapper target.

## At a power cut

| The power goes | The person saving | A worker | After the start |
|---|---|---|---|
| before COMMIT | no answer | not called | the save is not there |
| after COMMIT, sync not ended | no answer | not called | there or not, whole; if not, no later save is there |
| sync ended | no answer, or "saved" | may be called | **there, always** |
| a sync or a checkpoint fails or sticks | no answer; the server stops | not called | the start's mend above, or a refusal |

A reader under rule (a) may have seen for a few milliseconds a save that is then gone; under (b), never. Nothing
that survives can rest on a lost save, since SQLite keeps its log as a prefix. [reasoned from SQLite's format]

## The copy before a migration (replaces ruling 7 of 2026-12-25; all [reasoned], none built)

At a `start`, never under `dev`, when a migration is pending: after the lock, the checks and the start's mend,
before the first migration, so every refusal leaves the old server able to run. Beside the database, by SQLite's own
backup (the code `backup` uses), written under another name, checked, synced, then named `...before-0007`. The
database's size; about 5 s a GB by the figures in `decision-database.md`. No room (its size and the 64 MB floor):
the start refuses with both numbers, and the person frees room or says `--migrate-without-copy=0007`, which holds
for that migration only. Two pending: one copy before the first, named `.migrating` until a start has run them
all, so a second try after a failure does not replace it with a copy the old server refuses. One copy is kept.

## Tests, and the break each must catch (none written)

| Test | Must fail when |
|---|---|
| Simulation: a sync that ends after random ticks. No action's answer and no CALL leaves before a sync that began after the commits it could have seen | answers go at COMMIT; the sync covers the counter at its end; a save that wrote nothing is answered early |
| Simulation: a repeated action and a reload while a sync is stuck | "already voted" is said of a vote not on the disk |
| Simulation: a sync or a checkpoint fails, or never ends | an answer is sent anyway; it is tried again; the server waits for ever |
| Simulation: large pages under a slow sync | saves are refused for want of a buffer |
| Recovery fuzzer with memory and disk modelled apart, sectors lost in any order: every answered save is in the database, every called worker's entry in the log | the wrong file is synced; the log is not synced for a worker |
| The same: a hole in the `-wal` after a failed sync, a start, a power cut during its checkpoint | the start checkpoints without writing the log again |
| A real server: exit with a sync stuck (a suspended device) | the port stays open; the lock's state is not said |
| `dm-log-writes` on a rented machine, run regularly | `fdatasync` is not reaching the disk |
| The copy: killed at each step, no room, the second of two migrations fails | a half copy has its name; a second copy replaces the first |
| Benchmark gate: the mix and the pages' slowest 1% against the unchanged server | the loop waits for the disk |

## What the database adapter promises [reasoned]

`commit` does not wait for the disk. `durable_begin` puts everything committed so far on the disk beside the loop,
one at a time, and ends "done" or "failed". `checkpoint_begin`, the same shape. What is on the disk is a prefix of
the commits. A start writes anew whatever it cannot prove is on the disk, or refuses. A copy of itself to a file,
and its size. The server owns the numbers, the held answers, the CALLs, the 10 s and the stop.

**The session on two processes and one core:** a held answer holds no slot, so today's `wait_next` sleeps in
io_uring and the sync's end wakes it [read]. If the wait moves, the sync's end must be among what wakes the loop.

## The first step, for whoever picks this up

1. **Reproduce the start's fault** with memory and disk modelled apart, then show the mend removes it. It is the
   one place where this design could damage a database, and it needs no machine.
2. Rent one machine and run `measure-next/` with prototype 2: unchanged, answers held, pages held by table in both
   mixes, the checkpoint on the loop and on a thread; two cores and one; saves at 1, 8 and 64 connections; the
   slowest 1%; totals in every run. Prototype 2 has never run: expect to mend it first.
3. With those numbers the owner chooses: the price for saves, rule (a) or (b) for pages, the large buffers.
4. Then build, in this order: the sync through `io.zig` and `SimIO`; the adapter's side and the start; `held` and
   the server's part with its simulation tests; the checkpoint; the fuzzer; the copy before a migration.
