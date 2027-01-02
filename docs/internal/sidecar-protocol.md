# Sidecar Protocol Specification

The sidecar communicates with the server over shared memory (SHM).
This document is the complete adapter contract — everything a new
language implementation needs. The files it names (`packages/vectors`,
`src/dte`) are in
[the framework's source](https://github.com/hireAlanAyala/kissly).

What this protocol calls an **operation** is what a user of the
framework calls an **action**: the same thing, one name in the
handlers, the browser and the guide, the other in the wire, the
registry (`operations.json`), the manifest and the log. An adapter
reads and writes the wire's names as they are below, and shows its
users the word action.

## Startup

The server creates two SHM regions:

| Region | Name | Purpose |
|--------|------|---------|
| Request | `framework-{port}` | HTTP request dispatch (1-RT and 2-RT) |
| Worker | `framework-{port}-workers` | Async worker dispatch + QUERY sub-protocol |

`{port}` is the port the server listens on. The sidecar receives the
request SHM name as CLI arg 1. The worker SHM name is
`{request_name}-workers`. Both regions are POSIX shared memory (POSIX
`shm_open` — `/dev/shm/` on Linux, kernel-managed on macOS).

The server starts the sidecar of a TypeScript project itself, in the
project's folder (`node --enable-source-maps
framework/node/js/bin/framework-sidecar.js <shm name> <socket path>`), and
gives it the same two values in its environment, as `SHM` and `SOCK`. A
server started with `--sidecar=<path>` starts none and listens there:
whoever starts the sidecar gives it both.

A server that is killed leaves its two regions behind. The next server
on the same port removes and recreates them, so a machine holds one
pair per port.

## READY handshake

The sidecar receives the control socket path as CLI arg 2. After
connecting to it, the sidecar sends one READY frame. The server sends
no requests until it has accepted a READY: their clients get the
framework's failure page, saying nothing was changed and to try again
(`src/dte/failure_page.zig`).

Socket frame: `[len: u32 BE][crc32: u32 LE][payload]`, CRC as in
[CRC Convention](#crc-convention). A length of 0, like one past the longest,
ends the connection. READY payload (48 bytes):

```
[tag: u8 = 0x20][version: u16 BE][registry_checksum: u32 BE][process: u64 BE]
[handlers_fingerprint: u128 BE][build_digest: u128 BE][role: u8]
```

- `version` is `protocol_version` (32: a frame in shared memory has no checksum; 31: the packed files a handle deletes, `packDelete`, in
  its answer after its dispatches and before its items; 30: the files among the fields of a handle's data, vouched
  for in its CALL; 29: a render that answers with a file; 28: a failure's place, why a
  worker's query did not run, and how a route declined; since 27, the
  operation's time in microseconds; since 26, a failure's class, the first byte of a
  failure's data; since 25, rule H, the hand-off, in both
  regions, 24 having brought it to the request region; since 22,
  `process` is the id the server started the process with).
- `process` is this sidecar process's id, never 0: the one the server
  started it with, given in its environment as `FRAMEWORK_PROCESS`
  (decimal; another each time the server starts a process). A server
  that starts its sidecars (`kissly start` without `--sidecar`, and
  `kissly dev`) pairs only a process it started and has not reaped: the id must
  be one it gave, in the role it gave it with, and the kernel must put
  the process on the connection in that process's process group (it
  reads the peer's pid when the server accepts the connection, and that
  pid's group), and the process on the connection must be that process
  itself, the one the server started: not one it started (a shell
  that does not `exec`, `npx`). Such a READY stops the server, which
  says that a `node` that starts another process cannot be used: whatever maps
  the shared memory has to be the process whose end the server sees
  when it reaps it. A process that forks after it connected and leaves
  its mapping to its child is not caught: an adapter must not do it.
  It kills a process it gives up on by this id, which is its process
  group: a sidecar keeps every process it starts in its group. A
  process that leaves its group (`setsid`, a daemon) is not reached by that kill, and one that left before it
  connected, or that runs in another pid namespace (`docker run`), is
  refused. A worker process is started only so: without
  `FRAMEWORK_PROCESS` the SDK's worker host refuses to start. A request
  process someone else runs (`--sidecar`) draws 64 random
  bits for itself; that server pairs it unchecked, never kills it, and
  pairs no worker process. The server refuses a READY whose id is 0 or
  is another connected sidecar's. It names this id in the worker slots
  whose CALL is for this process (see [Worker Dispatch](#worker-dispatch),
  "Whose CALL").
- A process that cannot start sends no READY: it exits. Why, it writes
  as text (UTF-8, at most 8 KiB) in the file `FRAMEWORK_START_FAILURE`
  names in its environment, when the server gave one, and prints nothing
  of it. The server reads the file as it reaps the process, and says one
  reason once however many starts fail for it. The server made the file,
  empty: a process that does not find it there prints the reason instead,
  and never makes it. The server shows the first line, and the first that
  begins with `-->` (`--> path:line:column`), when it says the reason
  again in short.
- `registry_checksum` identifies the operation registry
  (`operations.json`) the sidecar was built from. Operations
  cross the wire as bare `u16` values, so a sidecar built from a different
  registry than the server binary would have every operation misread.
- `handlers_fingerprint` is a hash of the code this process answers
  with, taken once when it starts: the TypeScript SDK hashes the
  handlers' source it loads, the project's lockfile and its own source
  (`packages/ts/src/fingerprint.ts`). The server never refuses on it: it
  copies it into the failure record of each CALL the process answers,
  and `kissly replay` compares it with its own process's to say
  whether a different answer comes from changed code. 0 means unknown;
  an SDK that cannot say sends 0.
- `build_digest` names the build the sidecar's generated table is of.
  The scanner computes it when it writes the project file and the
  manifest, and writes it into both: in `framework/manifest.json` it is
  `build_digest`, 32 lower-case hex digits. The adapter's codegen copies
  it from the manifest into the generated table, and the sidecar sends
  it unchanged; an adapter never computes it. The server compares it
  with the digest of the build it was compiled from and refuses another
  build's, logging both. Two builds of the same operations have the
  same `registry_checksum` and may still differ in their routes, the
  queries the server runs itself or the functions bound, so the registry
  check alone would not see it. The fix is to build the project again
  and start the server that build makes. A server left running across
  `kissly build` refuses the next sidecar it starts until it is
  restarted. Replay does not compare it.
- `role` is what this process is for: 1 `requests`, 2 `worker`. The
  server starts each process with `FRAMEWORK_ROLE` in its environment,
  beside `SHM` and `SOCK` (`requests` or `worker`; a sidecar started
  without it refuses to start), and the process sends it back here. A request process is given
  request CALLs and never a worker's; a worker process is given
  workers' CALLs, one at a time, and never a request's. Any other byte
  is refused as a READY of the wrong length is, and so is a worker
  process past `worker_processes_max` ready ones.

`registry_checksum` is CRC32 (the same CRC as the socket's frames, no length
prefix) over these bytes for each operation, in ascending value order:

```
[value: u16 BE][name_len: u8][name: UTF-8]
```

Compute it from the registry the adapter actually dispatches with.
`packages/vectors/registry_checksum.json` holds a registry and its
expected checksum for testing an implementation.

The server answers a READY it refuses by closing the connection and
logging the reason. For a registry mismatch the log names both
checksums; for a build mismatch, both digests. The fix is to rebuild
the project against that server binary. Statuses are not part of the checksum: they cross the wire as
names.

## SHM Region Layout

The two regions have the same layout, and both follow rule H, the
hand-off (below): the request region, and the worker region (see
Worker Dispatch, where two of the words carry a run's queries).
`packages/vectors/shm_layout.json` (`handoff_region`) is the contract,
written from `src/dte/shm_layout.zig`.

```
Both regions (rule H, since protocol 25)

RegionHeader (a block of 64 KiB)
  slot_count: u16 LE @ 0    — number of slots in this region (1 to 32).
  _reserved:  u16 LE @ 2    — zero.
  frame_max:  u32 LE @ 4    — maximum frame payload size (bytes), a multiple of 64 KiB.
  zero to the end of the block.

Slot[slot_count]:
  SlotHeader (a block of 64 KiB)
    assignment:   u64 LE @ 0   — 0: free. g: assignment g stands. Server.
    owner:        u64 LE @ 8   — the process g is for (its id from READY).
                                  Server, only while assignment is 0.
    cancel:       u64 LE @ 16  — g: assignment g is cancelled. Server.
    reply:        u64 LE @ 24  — worker region: g + k, the answer to the run's
                                  k-th QUERY stands. Server. 0 in the request region.
    done:         u64 LE @ 32  — g: the process has finished with g. Process.
    turn:         u64 LE @ 40  — worker region: g + k, the run's k-th QUERY
                                  stands. Process. 0 in the request region.
    request_len:  u32 LE @ 48  — the CALL's length. Server, while it holds the slot.
    _reserved:    u32 LE @ 52  — zero, written and read by nobody.
    response_len: u32 LE @ 56  — the answer's length; 0: finished with nothing.
                                  Process, while it holds the slot.
    response_last: u32 LE @ 60 — 1: the process takes no CALL after this one and
                                  exits. Process, with each answer, before done.
    zero to the end of the block.

  request[frame_max]   — the server writes CALL frames here (and, in the
                         worker region, QUERY_RESULTs).
  response[frame_max]  — the process writes RESULT frames here (and, in
                         the worker region, QUERYs).

Total region size: 65536 + slot_count * (65536 + frame_max * 2)
```

Blocks are 64 KiB aligned, so with 4, 16 or 64 KiB pages each area of
a slot gets pages of its own. A process opens the object twice, once
read-write and once read-only, and checks that both descriptors have
the same inode. It maps everything from the read-write one, then maps
the region header and every request area again in place from the
read-only one. Writing into a request area then crashes the process,
and `mprotect` cannot make it writable again.

The reserved word and `response_last` held a checksum of each frame until
protocol 32, and every other offset is what it was. A process of
version 31 is refused at READY, before it is given a CALL. Its READY is
still read, since the socket's frame did not change: the server says which
version it asked for.

## CRC Convention

For frames on the control socket, READY's, and for no frame in shared
memory. CRC32 (ISO 3309, same polynomial as zlib). Computed over:
```
le_u32(payload_length) ++ payload_bytes[0..payload_length]
```
The 4-byte length prefix is included in the CRC to detect corrupted
length fields (a corrupted length produces a CRC mismatch rather
than a garbage read).

## Rule H, the hand-off (both regions)

Each slot, both areas included, is held by the server or by one
process, never by both. Holding passes from one side to the other
only through a store of a single word:

- **Publish.** The server hands a free slot to a process by storing an
  **assignment** number `g` for the CALL in it. Numbers go up by 128
  from 128 and none repeats within a region.
- **Done.** The process hands the slot back by storing **`done = g`**,
  whether it answered, skipped the CALL or could not read it. That
  store comes after everything else it writes for `g`; from then on
  it neither writes to the slot nor reads from it (the answer's
  length included) until a later assignment there is its own.
- **Reap.** A process that dies without storing `done` keeps the slot
  until the server has reaped it. The process mapping the region is
  the server's child (see READY above), so once it is reaped it can
  run no further instruction.
- **Cancel.** To give a CALL up the server stores `cancel = g`. This
  is a request, not a takeback: the slot remains the process's until
  `done = g` arrives.

Every load and store of the six words is an atomic with sequentially
consistent ordering (C `__ATOMIC_SEQ_CST`, Zig `.seq_cst`, Rust
`Ordering::SeqCst`). The host's 8-byte atomics have to be lock-free;
an adapter should fail to build where they are not. The lengths and
the two areas are ordinary memory. Only the side holding the
slot writes them, and the word stores order those writes for the
other side, so no compare-and-swap or fence is needed. Words are only
ever compared for equality, so an old value never matches a new one.

**Server publishes** (only into a free slot, `assignment` 0):
1. Write the frame into `request`, then set `request_len`.
2. Store `owner = P`.
3. Store `assignment = g`; this is the publish itself.

**Process takes** (for each slot it remembers `seen`, the assignment
it looked at last, and `ran`, the request id it last ran there):
1. Read `assignment` as `a`. If `a` is 0 or is `seen`, leave the slot.
2. Read `owner` as `o`.
3. Read `assignment` a second time. If it is no longer `a`, leave the
   slot and try it on the next poll, with `seen` unchanged. The
   server's two stores (`owner`, then `assignment`) are separate, so
   `o` is known to belong to `a` only when both reads of `assignment`
   agree.
4. Set `seen = a`. If `o` is some other process's id, leave the slot.
   If it is yours, the slot is yours until you store `done = a`.
5. Read `request_len`, check it against the area, copy that many
   request bytes into memory of your own, and check the header (tag,
   name length) on that copy. If any check fails, finish with nothing.
   Handlers only ever see the copy, not the shared area.
6. If the copy's request id is `ran`, finish with nothing; otherwise
   set `ran` to it.
7. Read `cancel`. If it is `a`, finish with nothing and do not run.
8. Run the CALL.

**Process finishes**: first confirm that `assignment` is still `a`
and `owner` is still your id; if either changed the server is broken,
so abort without storing anything. To answer, write the RESULT into
`response`, set `response_len`, and store `done = a`. To finish with
nothing, set `response_len` to 0, and store `done = a`. Once `done` is stored, touch nothing of the
slot under `a` again: keep, in your own memory, which assignment you
hold each slot under, and refuse any write under one you have
finished.

**Server reads** once it sees `done == g`. If the CALL is still
waiting, it checks `response_len` against the area, copies that many
bytes into its own buffer and checks the request id on that copy. A whole answer
goes on to the request, and the server **reclaims** the slot with the
single store `assignment = 0`, writing nothing else there before the
next publish. A zero length or any failed check fails the CALL
immediately as a protocol violation (after `done` no answer can still
come): the server gives up on the process (its connection is ended,
and a process the server started is killed) and holds the slot,
giving it no CALL, until that process is reaped. If the CALL
was given up, the server reads nothing and reclaims the slot.

**Server gives a CALL up** (in the request region its client left, or
its stream ended; in the worker region its run's deadline passed, or
it asked one query too many): it
stores `cancel = g` and the slot remains the process's. The CALL's
time limit (`sidecar_response_timeout_ms`) is counted per slot from
the publish and keeps counting after the give-up. When it runs out
the process is killed, and its slots return to the server when it is
reaped. A server started with `--sidecar` and no command kills nothing
and sees no reap: such a slot is quarantined, and comes back only if
its process stores `done = g` after all. Each new CALL goes to the
process with the least in hand: the slots it holds, given-up ones
included, and the requests between their two round trips, whose next
CALL goes to it.

**The region is fresh**: each start creates it exclusively and fills
it with zeros, and the server checks that all words of all slots are
0 right after zeroing, before any process is given the region's name.
From then on the words are memory a process can write, and the server
decides by its own record of each slot, never by reading one back.
Assignment numbers restart at 128; the server uses every multiple of
128 below 2^63, and stops at the publish after the last.

The models and checks behind this rule (every interleaving of one
slot, a worker's turns and stops among them, the rule as C11 threads
under ThreadSanitizer, litmus tests under RC11, the aarch64
instructions) are in `docs/internal/models/handoff/` and run by
`src/scripts/handoff_checks.sh`; the server's own code and the
process's (the core, below) run on threads under ThreadSanitizer in
both regions (`src/handoff_tsan_test.zig`), and in separate processes
in the transfer test (below). That the run on threads can fail is one of
the script's checks (`tsan`): the server's load of `done`, and its load
of `turn`, each made relaxed in a build of its own, must be reported as
a race.

## What is checked

A frame in shared memory has no checksum. What stands between a wrong
frame and its use, and where:

| What is wrong | Who refuses it |
|---|---|
| An answer or a QUERY of another request: swapped, stale, or copied to the wrong place | The core, before it stores it (`NOT_THIS_CALL`), and the server again on its own copy: "another request's" |
| A length past the area | The side that reads, before it copies |
| A length of 0 | The server: "it finished with no answer" |
| A length too short for the frame's header | The side that reads |
| A length that is wrong and inside the area | A request's answer: its parser, which accounts for every byte. A worker's failure and a RESULT that names nothing: their parsers, the same. A worker's named data: the check that it is JSON, nearly always. A QUERY cut short, or with bytes after its last parameter: its parser. A CALL or a QUERY_RESULT: the adapter, which reads to the last byte |
| A tag or a flag that is not one of the kind's | The side that reads |
| A QUERY_RESULT of another query | The core: `BROKEN` |
| A slot that is not the process's, a ticket that is finished | The core stops the process, or answers `NOT_HELD` |
| `done` stored before the bytes, or an order the processor changed | Rule H's words, all sequentially consistent, held by the models and by the runs under ThreadSanitizer |
| A process or a server of another version | READY |

## What nobody is told of

Bytes that change after they were copied, in a frame that is otherwise
well formed, are taken as they are:

- **A stray write into an answer** while it waits for the server, by code in
  the application's own process that writes through a bad pointer: a native
  library, never JavaScript. In a value, a page or SQL it is used as it
  stands, so a wrong value can be saved. The time between the copy and the
  server's reading is microseconds. The same code can as well damage the answer
  before the copy, which no checksum on the message sees either.
- **A copy that is not whole**, if the core had such a fault. The transfer test
  compares every byte of its messages to see that it has none.
- **A CALL or a QUERY_RESULT changed after it was written.** Only the server can
  write there: a process has that memory read-only.

Until protocol 32 a CRC-32 on each message refused the first (1,000 of 1,000
planted). The owner accepted its loss on 2026-12-30: `docs/plans/sidecar-core.md`,
"Decided by the owner". On record as tests: "not caught: a stray write ..."
(`src/dte/shm_process.zig`), "handoff, Node: a stray write into a finished answer"
(`src/project_tests_handoff.zig`), and the scenarios `torn-copy`,
`stray-write`, `stray-write-run` and `wrong-byte-...` of the transfer test.

## The core's calls

The process side of rule H is written once, as the core
(`src/dte/shm_process.zig`, `Core`). A process is never given an
address in the shared memory. It takes a CALL as a copy in its own
buffer, with a **ticket**; it builds its answer in its own memory and
hands the bytes back with the ticket. One function of the core
(`publish`) checks that the slot is still the process's, copies the
bytes into the answer area and stores the word that hands the slot
over. So a handler that was given up on and writes late writes its own
memory, and the ticket it still holds is dead: it reaches no slot.

A ticket is one number that names the core that gave it as well as the
CALL: a number that no core of the process gives twice, with the slot's
index (under 32) in its low bits. It is not made from the assignment.
The server numbers each region's assignments from the same start, and
again at every start, so the first CALL of the request region, the
first run of the worker region and the first CALL after a restart all
come under one assignment; a ticket made of it would be good in the
wrong core. Each core takes its numbers from one counter of the
process, and every call that takes a ticket compares it with the one
the core holds for the slot: another region's ticket, or one kept
across a restart, is `not_held` and changes nothing.

| Call | Given | Statuses |
|---|---|---|
| `take` | a buffer of the process's | none, busy, a CALL (ticket, frame, request id, name, arguments) |
| `finish` | ticket, the answer's bytes (none: finished with nothing) | ok, not_held, query_stands, too_long, not_this_call |
| `stopped` | ticket | ok, stopped, not_held |
| `query` | ticket, the QUERY's bytes | ok, stopped, not_held, query_stands, queries_spent, too_long, not_this_call |
| `reply` | ticket, a buffer of the process's | the QUERY_RESULT, waiting, stopped, broken, not_held, no_query |
| `collected` | the ticket finished last in its slot | ok (the server took the slot back), waiting, not_held |

What the core keeps of each slot is in its own memory, under a lock of
that slot. Every call but `take` compares the ticket with it first, and
the check and the last store are one step under the lock: of two
threads that finish one ticket, one finishes and the other is told
`not_held`. Which call may follow which:

| The slot is | Call | It becomes | Status |
|---|---|---|---|
| free (and: a dead, invented or another slot's ticket) | finish, query, reply, stopped | free | not_held; nothing of the slot is loaded |
| free | take, a CALL of this process's | running | the CALL |
| free | take: a CALL it cannot read, has run, or given up before it ran | free; `done = g` stored with nothing | none (counted in `refused`) |
| any | take while another thread is in take | the same | busy |
| running | finish with no bytes | free | ok |
| running | finish, the answer naming the CALL's request id | free | ok |
| running | finish, longer than the area | free, finished with nothing | too_long |
| running | finish, another request id, or under 9 bytes | free, finished with nothing | not_this_call |
| running | query (the run's next, at most 65) | standing | ok |
| running | query, `cancel = g` | running | stopped; nothing stored |
| running | query after the 65th was answered | running | queries_spent; nothing stored |
| running | query, too long; another request id or under 11 bytes | running | too_long; not_this_call; nothing stored |
| running | reply | running | no_query |
| standing | reply, `cancel = g` | standing | stopped |
| standing | reply, `reply` not yet `g + k` | standing | waiting |
| standing | reply, `reply = g + k` | running | the QUERY_RESULT, or broken (not this query's answer) |
| standing | query | standing | query_stands; nothing stored |
| standing | finish, not stopped | standing | query_stands; nothing stored |
| standing | finish, `cancel = g` | free | as from running: the server then reads only `done` |
| running, standing | stopped | the same | ok or stopped: one load, no lock |
| running, standing | take | the same | passed over: its assignment is the one seen |

The process writes the request id in each frame it hands over and the
core compares it with the CALL's; the server compares again on its own
copy. A QUERY's id is the process's to choose, and the core keeps it
for the reply's check. The core clears what an earlier frame left in
the process's buffer past the end of each frame it copies in, so a
handler never sees another request's bytes there.

`collected` is a worker process's last look. One whose run was stopped
finishes, waits until `collected` says ok, and exits: an exit before
that would look to the server like a process that died holding the
slot. It loads the slot's assignment and nothing else of the region.

A take that finds a slot it still holds given to another process stops
the process there, as a finish into such a slot does.

`leave` is for a worker process that will exit after a run that failed
(the Zig adapter, when a read of the run failed: no code of the worker
may run after it, and a function is left only by the process's end).
The answer it then finishes with says it is the last (`response_last`,
stored before `done`), so the server learns in one look what the run came
to and that the process is to be given no other, and replaces it. The
core shuts the socket down only once that answer is stored. Until
2027-01-01 it did so first, and a server that read the close in between
ended the run as one whose process had died, and killed the process
before it could say why. A process that stays after a failed run
(TypeScript's, Rust's) calls nothing, and may be given its next run in the
same look.

An answer stored whole (`done = g`) is taken also when its process has
ended since, whichever the server learns of first: a run's
(`WorkerDispatch.lost_answer_take`) and a request's
(`Processes.sidecar_answers_take`). One the process had not finished is
never read. Not taken either is what else a process had answered when it
broke the protocol.

## The core as a library

`src/sidecar_core.zig` puts the core behind a C boundary:
`libsidecar_core.a`, and the header `packages/core/sidecar_core.h`,
which is written from the library's own types and checked against the
committed file (`zig build vectors`). It is what a sidecar in any
language links. It links no C library itself (Linux system calls), and
takes four names from the process it is in: `environ`, `memcpy`,
`memset`, `getauxval`. It starts no thread and never calls back. Its
cores are its own static memory; the one thing it allocates is a page
that tells a forked child from its parent.

| Function | Thread | What it does |
|---|---|---|
| `sidecar_about_read` | any | the protocol's number, `frame_max`, and how many cores and frames there are, for an adapter to compare with its own |
| `sidecar_open` | owning | a sidecar's start: reads `SHM`, `SOCK`, `FRAMEWORK_ROLE` and `FRAMEWORK_PROCESS`, maps the region, connects; a refusal is in words |
| `sidecar_open_region` | owning | for an adapter that keeps the socket itself: a region by name, a process id and a role. No socket, no READY: `take` at once, and the adapter learns of the server's end |
| `sidecar_close` | owning | gives the core's place back; the caller promises that no call is running on it |
| `sidecar_ready` | owning | sends READY: the adapter gives the registry's checksum, the handlers' fingerprint and the build's digest; the rest is the core's |
| `sidecar_frame_open` | any | makes a frame of a buffer of the adapter's, which `take` and `reply` copy into |
| `sidecar_take` | owning | `take`; with nothing found, `idle_ms` says how long to wait, 0 for not at all |
| `sidecar_finish`, `sidecar_stopped`, `sidecar_query`, `sidecar_reply`, `sidecar_collected` | any | the calls above |
| `sidecar_leave` | owning | a worker process says it is leaving, before its last finish, which then says so; `take` and the waits say `ENDED` from then on, and the socket is shut down once nothing is held |
| `sidecar_wait` | owning | sleeps up to the milliseconds given, never with 0; says `ENDED` when the server closed the socket |
| `sidecar_wait_arm`, `sidecar_wait_descriptor` | owning; the descriptor is polled from any | for an adapter with an event loop of its own: whether to sleep and how long, and the descriptor the sleep ends on |
| `sidecar_info_read`, `sidecar_counters_read` | any | the region's size, its slots, the process and its role; the looks that gave the processor up |

**Cores.** A process has one core for each region it is a process of.
At most 48 are open at once (`cores_max`): a sidecar has one, and a
test that plays every process of one server has 32 processes of
requests and 16 worker processes. One more is refused in words. A
second core for the same region and the same process id is
`OUT_OF_ORDER`: it would take the first one's CALLs. A closed core's
pointer answers `OUT_OF_ORDER` until a later open is given its place;
from then on it is that core's pointer, where a ticket of the closed
core is `NOT_HELD` (no number is a ticket twice in a process). A frame
of the closed core is not safe so: its pointer is `INVALID` only until
the new core has made as many frames, and then names one of them. An
adapter keeps no frame past the close of its core. Nothing checks that
no call is inside a core when it is closed: a count of the calls would
put two locked instructions on every call, `sidecar_stopped` too, which
has none; the header states the promise.

**Once in a process.** Which cores are open is the library's own
memory, so the library is linked once in a process. Two copies of it
(two shared objects that each hold the archive) both open the same
region as the same process, and both take the same CALL. No mark that
both could see is kept: one left by a process that died would refuse
the rightful open after it.

**What the archive shows.** The `sidecar_*` functions and no other
name, and it takes four from the program's C library (`environ`,
`getauxval`, `memcpy`, `memset`). The compiler's support code is not in
it: bundled, it gave the host program the archive's `memcpy` and `sin`
in place of its C library's, and on ARM a stack guard that is a
constant. `src/archive_names.zig` reads the archive's symbol tables in
`zig build test-transfer` and fails on any other name, defined or
needed.

**States.** Closed, opened (`open`), ready (`ready`), ended (a wait
found the socket closed). `take` and the waits are refused before ready
(`OUT_OF_ORDER`) and say `ENDED` after the end. A core opened by
`open_region` is ready at once and never ended; `ready` and
`wait_descriptor` are `OUT_OF_ORDER` for it, and `wait` only sleeps.
`open` waits at most five seconds for a server that does not take its
connection (`connect_wait_ms_max`), and is then refused in words.

**Frames.** A frame is the core's: the adapter gives a buffer of at
least `frame_max` bytes once (`sidecar_frame_open`) and gets a pointer
it cannot read. The core keeps how many of the buffer's bytes an
earlier frame may have left, so the adapter cannot get that count
wrong; a CALL comes back as offsets and lengths into the buffer. A core
has 64 frames (`frames_max`: two for each CALL it can hold), freed
together by `close`. A frame in two calls at once is `BUSY`. A take
copies over whatever the frame held, a CALL that is not finished too:
the core cannot know whether the adapter copied that CALL out (the
TypeScript adapter does) or still reads it there, so an adapter whose
handlers read a CALL in its frame gives each CALL a frame of its own.

**Arguments.** The caller is another language, so an argument that
cannot be right is `INVALID` and never an assertion: a null pointer, a
pointer that is no core of the library or no frame of the core, a
buffer too small or already a frame's, a wait over a minute, a role
that is none. A QUERY in a process of requests is `OUT_OF_ORDER`.

**The checks are in the library as shipped.** Every check the core
makes of a word another process can write is an `if` that ends in
`@panic`, with a line of its own, and none is an assertion: they stand
in a build without safety too. The library is built ReleaseSafe all the
same, and does not compile in another mode, for the assertions of its
own memory.

**Signals and fork.** No function may be called from a signal handler:
the thread the signal interrupted may hold a slot's lock. A child made
by `fork` never uses a core: it has its parent's memory and not its
place with the server, and a lock in it may be held by a thread it does
not have. The core stops such a child at its first call with a line (a
page the kernel empties in a child, `MADV_WIPEONFORK`), and the region
is not in the child's map at all (`RegionMap`). That holds for a child
that would open a core of its own as well: a program that wants
children with cores forks before its first open, or starts each child
as a program of its own. The region is mapped between two pages with no
access, so that a store past either end faults. A signal that arrives
during `sidecar_wait` ends the sleep, with `OK`: a process whose timer
signal is shorter than its wait still returns from it.

**Idle.** The rule is in the core, so that every language has the same
one (`idle_ms`): a request process looks again at once for 10 ms after
its last CALL, then every millisecond; a worker process the same, but
every millisecond while a run is on (the most a stop waits) and every
5 ms once it has had none for a second. A process that may run on one
processor only gives it up after each look that finds nothing, a
`take`'s and a `reply`'s (`counters.yields`). `sidecar_wait` sleeps in
the core; `sidecar_wait_arm` gives the same time to an adapter that
sleeps in its own loop on the descriptor. Today the descriptor is the
server's socket and becomes readable only when the server ends: the
server does not yet wake a process for a CALL.

When the server breaks rule H the core writes one line to standard
error and aborts the process. The lines: a slot published again, or
given to another process, while this one holds it; a slot whose `done`
says finished before this process finished it; an assignment that is no
multiple of 128; a run's `turn` that is not what this process stored; a
QUERY handed over while the run's last stands unanswered. The same for
the descriptor of `sidecar_wait_descriptor` closed by the adapter.

## The transfer test

`zig build test-transfer` runs the server's real code
(`src/transfer_driver.zig`) against processes written in C over the
header alone (`packages/core/test/transfer_client.c`). Every byte both
sides send is computed from the CALL's request id, in both languages,
and every byte that arrives is compared: requests with their answers,
workers' runs with their queries, rows and results, in sizes from
nothing to the largest a frame holds. One scenario idles as an adapter
with its own event loop does (`sidecar_wait_arm` and a poll of the
descriptor), and one keeps the server's socket itself: it connects,
says READY and opens the core by the region's name
(`sidecar_open_region`). Two scenarios (`loop-shown`, `loop-stopped`) run
the loop an author is shown, `packages/core/serve.c`, as it is written.
500,000 messages every day,
5,000,000 with `zig build test-transfer-full`. The same step counts the
names the archive shows (`src/archive_names.zig`) and runs the
library's own Zig tests built as the library ships, ReleaseSafe.

Then one fault at a time. A fault planted in the library is in a second
library, `src/sidecar_core_planted.zig`, which only the test links: the
shipped one has no fault to turn on.

| Fault | Where | Caught by |
|---|---|---|
| answers swapped between two CALLs | the client | the core: `NOT_THIS_CALL`, both finished with nothing |
| the same, the core's check of the request id skipped | planted | the server: "another request's" |
| `done` stored before the answer's bytes | planted | the server: "it finished with no answer" |
| half of what follows the answer's request id copied (torn) | planted | the test's comparison, and nothing else |
| a byte of an answer, or of a run's result, written over after the copy (a stray write) | planted | the test's comparison, and nothing else |
| the answer copied one byte in | planted | the server: "another request's" |
| a length past the end of the area | planted | the server: "a length past the area" |
| a ticket finished twice (stale), the core's check of it skipped | planted | the core stops the process: "a store into a slot this process does not hold" |
| a QUERY handed over while one stands, the check skipped | planted | the core stops the process: "a QUERY handed over while the run's last stands unanswered" |
| the descriptor the core gave to poll, closed | the client | the core stops the process at its next wait, or at its close, with its line |
| a wake lost: the core sleeps past what was asked | planted | a CALL stands untaken while its process sleeps |
| a `fork`'s child let into the core, the region left in its map | planted | the client: the child is not stopped |
| one byte of an answer, of a run's result, or of a QUERY's SQL, changed | the client | the test's comparison, and nothing else |
| a READY with another fingerprint than the handlers' | the client | the test's check of READY |
| one byte of a CALL, or of a query's rows, changed | the server | the client's comparison, and nothing else |
| a held slot published again | the server | the core stops the process |
| a held slot given to another process | the server | the core stops the process at its next take |
| the same, to a process that takes no more, then stopped | the server | the core stops the process at its finish |
| a run's slot given to another process while its QUERY stands, and the QUERY answered | the server | the core stops the process at its next QUERY, or at its finish when it asks no more |
| every wrong call (dead, invented or another slot's ticket, the assignment as a ticket, a second finish, a QUERY while one stands or in a process of requests, two threads taking, a frame too small or over another, a pointer that is no frame, calls before `open` and `ready` and after `close`, a second open, a second core by the region's name under this process's id, a wait of thirty seconds under a signal every millisecond) | the client | a status each, and every byte still right |
| a child made by `fork` calls the core, each of its 16 functions in a child of its own | the client | the core stops the child, with its line |
| an environment the server never writes (a name missing, empty or a path, a role or an id that is none, no region) | the test | `open` answers `REFUSED`, in words |

Where a fault needs two sides to meet, one waits for the other: the
planted library holds `done` until the server has read the slot, the
server leaves a QUERY unanswered until the second one comes, and a CALL
is known to be held by the answer to the CALL after it, a run by its
first QUERY. Each fault's
scenario fails when its fault is taken out.

"And nothing else": a real server may take such a frame as it is
([What nobody is told of](#what-nobody-is-told-of)). The run lists those
scenarios at its end (`Scenario.unseen`).

If the server gives a slot again while the core still holds it, or
takes it back before `done`, the server is broken: the core says so in
one line and stops the process, as before.

What a test stores that no core would (an answer of another request, a
QUERY of no kind) is written by `src/dte/testing/process_fault.zig`,
named as a fault. The TypeScript process runs this core: its native
addon (`packages/ts/native/shm.c`) is linked with the library and calls
it, and touches no slot itself.

## Frame Types

The request region and the worker region use the same frames:
`request_id` is 64 bits in every one. An id is never reused, so a
late frame from an earlier use of a slot can never be taken for an
answer to a later one.

### CALL (0x10) — server → sidecar

```
[tag: u8 = 0x10]
[request_id: u64 BE]
[name_len: u16 BE]
[name: name_len bytes]        — function name (e.g., "handle_render")
[args: remaining bytes]       — function-specific payload
```

A CALL is exactly as long as its fields say. One that is shorter, or has
bytes left over, cannot be read: the adapter answers a failure of class
`call_unreadable` and runs no action. It never reads a shorter field in
its place, and never reads past the CALL's end, where a shared buffer
may still hold an earlier frame's bytes.

The server sends no such CALL. Every CALL the sidecar simulation's tests
record is read to its last byte, and a test that finds one cut short or
with bytes after its args stops (`calls_as_text_check` in
`src/sim_sidecar_harness.zig`): a request in one trip and in two, a
submitted operation, a cron's run. A worker's CALL and the answers to
its queries are not read so by any test yet.

### RESULT (0x11) — sidecar → server

```
[tag: u8 = 0x11]
[request_id: u64 BE]
[flag: u8]                    — see below
[data: remaining bytes]       — function-specific payload
```

| Flag | Value | Meaning | The client gets |
|------|-------|---------|-----------------|
| success | 0x00 | `data` is the function's result | the rendered page |
| failure | 0x01 | the sidecar ran the CALL and refused it (a handler threw, an assertion failed, a limit refused at the call, a CALL it could not read); `data` is the failure's class, its place and its text (below) | the failure page, "nothing was changed, trying again will not help", and nothing of the text |
| route_declined | 0x02 | the request is refused: its route turned it away, or no route is for it; `data` says how, and whose route (below) | the same response as an unknown URL |
| rerouted | 0x03 | the rows sent are not the ones the named operation's `prefetch` asks for; `data` is its `route_prefetch` result | the rendered page, after one more CALL |

With `failure`, `data` is (protocol 28):

```
[class: u8]
[place_len: u16 BE][place]    — the line of the project to open, as `src/a.ts:14:22`; empty when none is known
[text_len: u16 BE][text]      — what went wrong
```

| Class | Value | Means, in every language | Cause in the failure record (kind) |
|---|---|---|---|
| `threw` | 1 | handler code failed in any way but the SDK's assert: a throw of any type, a panic of any origin | `sidecar_failed` (application); a worker's run, `worker_failed` |
| `assertion` | 2 | the SDK's `assert` was not given true, caught or not; the place says where | `sidecar_assertion` (application) |
| `limit` | 3 | the SDK refused something at a call, a limit of the wire's (`reference-limits.md`), or a whole number the language cannot hold exactly ([Type Tags](#type-tags)); the text names the limit | `sidecar_limit` (limit) |
| `call_unreadable` | 4 | the SDK could not read the CALL, and ran no handler | `sidecar_call_unreadable` (protocol) |

The text is at most `failure_text_max` (1024) bytes, cut on a
character. The place is at most `failure_place_max` (512): of a longer
one keep the end, which has the line. A failure with a byte that is no
class, a part over its limit, or bytes missing or left over breaks the
protocol: the request fails, the sidecar's connection is closed and its
process killed. The server writes the two as `text (at place)`; do not
put the place in the text as well. `packages/vectors/frames.json` holds a failure of each class.

A failure of any class costs the process nothing: it answers its next
CALL as if this one had not been. An adapter keeps no state from one
CALL to the next. An adapter that cannot vouch for its own state (a
panic outside a phase, an exception in its own loop) does not answer:
it ends its process, and the server fails the CALLs that process held
and starts another, as for any process that ends.

On a server started with `--development` (what `kissly dev`
passes), an `assertion` stops the server: its record is written, its
failure page sent, then the server exits with code 3, and `dev` says
the record's text and starts it again at the next save. A worker's
`assertion` stops such a server too, once its record is written. On
any other server the request, or the run, fails, and the server goes
on.

The server writes the text to its own log, with unprintable bytes
escaped, and the class as the cause, in the one line a failure has
(`error[sidecar_assertion]: request .<operation> (application, <stage>):
..., at <place>; saved: nothing; cause: <reason>; help: ...`). That log is where an operator reads
why a request failed; a sidecar's own output may go nowhere. The client
is never sent the reason.

**How the text begins.** The text of a failure in a request's function
begins with the function and the operation, then what went wrong:

```
[handle] .create_order: x is undefined
```

The word in brackets is `route`, `prefetch`, `handle` or `render`; the
name is the operation's in the registry, after a space and a dot, and a
colon ends it. The server reads the operation from there when the CALL
does not settle it: in answer to `route_prefetch`, and to a
`handle_render` with a route section. A text that begins otherwise is
still taken, but the log and the failure record of a `route_prefetch`
then name no operation. Nothing is dispatched by it. A limit refused in
one of these functions begins the same way. A CALL that could not be
read ran no function, and its text has no such beginning. Nor has the
text of a worker's failure: the server knows which worker it ran.

**How an assertion is told from another failure.** By the class alone:
the server never reads the text for it. The adapter knows its own
`assert` by a mark it puts on what that `assert` raises, never by the
message or the type, which a handler can make itself. The mark stays when
the function's name is put before the text. An assertion the handler
caught still fails the CALL: the adapter keeps it and answers with it
when the function ends. The text is `assertion failed`, and the place is
the line that called `assert`. Rust's `assert!` is the language's own: the
adapter knows it by its line, which the build read, and the text is what
the panic said (`assertion failed: n >= 0`, or the developer's words). What
that cannot tell apart is beside the code
(`packages/rust/sdk/src/boundary.rs`, `assertion_said`).

A sidecar that sends `failure` is alive and ran the request, so the
same request fails the same way: the client is told trying again will
not help. Send it only for that. Failures a retry can mend (no sidecar,
one that died, no answer in time) the server sees itself, and tells the
client to try again.

With `route_declined`, `data` is (protocol 28):

```
[decline: u8]                 — how, below
[operation: u16 BE]           — the operation whose route it was; 0 for no_match
[id_len: u16 BE][id]          — id_malformed: what it returned as its id, as text, cut to `declined_id_max` (64) bytes; else empty
```

| Decline | Value | Means | Cause in the failure record |
|---|---|---|---|
| `returned_null` | 1 | the route ran and returned null (`None`) | `route_null` (application) |
| `returned_nothing` | 2 | the route ran and returned nothing at all: a path through it has no `return` | `route_nothing` (application) |
| `id_malformed` | 3 | the route returned an id that is not one ([handle_render CALL args](#handle_render-call-args)) | `route_id_malformed` (application) |
| `no_match` | 4 | no route of the table takes the method and path: none ran | none: a line in the log |

One route runs for a request, so there is one to name. A
language whose types leave a route no way to return nothing, or an id
that is none, never sends those two. The browser is told the same for
all four; a development server says which on the page. An answer that is
not of this layout breaks the protocol.

`route_declined` is valid only in answer to a CALL that asked for
`route`: `route_prefetch`, or `handle_render` with a route section.
`rerouted` is valid only in answer to `handle_render` with a route
section. In answer to anything else either breaks the protocol: the
request fails, the sidecar's connection is closed and its process
killed.

### QUERY (0x12) — sidecar → server (worker SHM only)

Sent during worker execution when the worker calls `db.query()`,
`db.queryAll()`, `pack()` or `unpack()`.

```
[tag: u8 = 0x12]
[request_id: u64 BE]
[query_id: u16 BE]            — per-worker query counter
[sql_len: u16 BE]
[sql: sql_len bytes]
[mode: u8]                    — 0x00 = single row, 0x01 = all rows,
                                0x02 = pack, 0x03 = unpack
[param_count: u8]
[params: type-tagged values]
```

**Files** (protocol 29). The bytes of a packed file never pass this
region: the server answers with an address, and the adapter sends the
file there, or fetches it, over HTTP. `sql_len` is 0. The answer is a
row set of one row.

| Mode | Parameters | The row |
|---|---|---|
| `pack` | size (integer), content type (text), public (integer, 0 or 1) | `address`, `type`, `name` |
| `unpack` | the name (text) | `address`, `type`, `size` |

To `pack`: `PUT` the bytes to `address` with the headers `Content-Type:
<type>`, `Content-Encoding: identity`, `If-None-Match: *` and the exact
length. 200, or 412 (an earlier try saved it: nothing else can have this
name), is done, and only then is `name` given to the worker. To
`unpack`: `GET` the address, and hold the answer to `size`. No answer,
or 408, 409, 429 or 5xx, is worth a second and a third try, as every
call here can be made twice; any other status is the store's last word.
Follow no redirect, and put the address in no message: it opens the file
to whoever has it. A mode is refused, as a query is, with a reason (a
type that is not taken, a size over 16 MiB, a name of another server's).

### QUERY_RESULT (0x13) — server → sidecar (worker SHM only)

```
[tag: u8 = 0x13]
[request_id: u64 BE]
[query_id: u16 BE]
[outcome: u8]                 — 0: the query ran; else why it did not (below)

outcome 0:
[row_set: remaining bytes]    — serialized rows (see Row Set Format)

any other outcome:
[text_len: u16 BE][text]      — the reason, in the database's words or the server's
```

| Outcome | Value | Why the query did not run |
|---|---|---|
| `sql` | 1 | SQL the database cannot run, one that writes, parameters that do not match |
| `constraint` | 2 | a rule of a table (no query meets one) |
| `several_rows` | 3 | a second row for `db.query` |
| `rows_unexpected` | 4 | another number of rows than a write said (no query meets one) |
| `limit` | 5 | rows, or a value, over a limit of the row format |
| `locked` | 6 | another program held the database's lock |
| `disk_full` | 7 | no room on the disk |
| `database` | 8 | the database's file, its disk or the memory failed |

The reason is 1 to `query_failure_text_max` (256) bytes (protocol 28).
The adapter must give the worker an error that carries it, and "no
rows" for a row set with no rows. A worker that does not catch the error
has thrown it, so the reason is in the failure its run answers, and so
in the failure record and the failure operation's data.

A worker that the server gave up on (its timeout passed) may still be
running in the adapter. The server stores `cancel = g` and gives the
slot to no other run until the process stores `done = g` or is reaped.
Before handing a QUERY over, load `cancel`; when the run's function
returns stopped, finish with nothing
([Worker Dispatch](#worker-dispatch), "Stopping a run").

## Type Tags

Used in SQL parameters and row set values. Each value is its tag (one
byte) followed by the bytes this table gives it. In SQLite a type belongs
to a value, not to a column: one column can hold NULL in one row and
text in the next, so every value carries its own tag.

| Tag | Value | Wire Format after the tag |
|-----|-------|-------------|
| integer | 0x01 | i64 LE (8 bytes) |
| float | 0x02 | f64 LE (8 bytes) |
| text | 0x03 | u16 BE length + UTF-8 bytes |
| blob | 0x04 | u16 BE length + bytes (an empty blob is length 0, not null) |
| null | 0x05 | nothing |

A handler's null is the only value written as null. A value the
language has for "not there" (`undefined`), and a float that is NaN,
which SQLite would store as NULL, are refused where the handler gives
them, the CALL answered as a failure that names the parameter.

An integer the language cannot give a handler exactly is refused too,
never rounded, with class `limit` and a text that names the query, the
column and the value. JavaScript's number is exact from -(2^53 - 1) to
2^53 - 1 (`Number.isSafeInteger`), and the TypeScript SDK refuses an
integer outside it in a row, and in a parameter a number from 2^53 to
2^63, either side of zero, which may be one it rounded. A language whose
integers are 64 bits, as Rust's `i64`, has nothing to refuse.

A boolean has no tag. A handler's `true` is written as the integer 1 and
`false` as the integer 0. A cell that a typed language reads as a boolean is
false for the integer 0 and true for the integer 1; any other integer and
any other tag are refused, as a cell of another type than was asked for.
JavaScript gives the handler the integer. The cases are `values` and
`booleans` of `param_vectors.json`.

A column's name the row does not have is a mistake too, never "no
value": where a language would read it as one (`undefined`), refuse it
where the handler reads it, naming the columns there are. The same for a
name the prefetch did not return.

## Function-Specific Payloads

### The operation's context: its time, who is asking, its seed, its order of dispatch

The args of every CALL of an operation (`route_prefetch`,
`handle_render`, `submitted_prefetch`) begin with its context, 92 bytes
(`operation_context_size`):

```
[now_us: u64 BE]              — microseconds since the Unix epoch, never 0
[visitor: 16 bytes LE]        — the browser's id; 0 for a submitted operation or a cron's run
[user: 16 bytes LE]           — the user signed in; 0 for nobody (always 0 when visitor is)
[seed: 32 bytes]              — the operation's randomness; never all zeros
[dispatch_page: 16 bytes LE]  — the page that called; 0 for none
[dispatch_order: u32 BE]      — the call's place among the page's calls, from 1; 0 for none
```

The server reads its clock once a tick and an operation takes that
reading when it starts; one that may write takes one microsecond after
the last time given to such an operation when that is later. Every CALL of that operation carries the same
value: the two of a two-trip request agree, however long they are
apart. The adapter gives it to each function of the operation twice:
as `now` (`req.now`, `ctx.now`), whole milliseconds, the value divided by
1,000 and rounded down, and as `now_us`, the value itself. A handler
uses them instead of the system clock. The operation submitted for a worker's end is an
operation of its own, with its own time. Worker CALLs carry none.

The times of operations that write are strictly increasing, in the order
they commit; their `now` may repeat, and never goes back. A read's is the wall clock: two reads may carry the same time,
and a later one an earlier time after the clock is set back. The server's log entry for the operation is stamped
with it, in seconds (rounded down). A value an adapter cannot give its
handlers exactly (the TypeScript SDK: 0, or past 2^53) is refused as a
failure.

A prefetch parameter whose manifest source is `{ "source": "now" }` is
`now`, in milliseconds, written as an integer: the server writes it into the params
of a 1-RT `handle_render`, and the adapter works it out from the time
it was sent.

`visitor` and `user` come from the request's signed cookie, `__Host-visit_id`,
checked by the server once per request. A request without one, or
with one that does not verify, is a new visitor: the server makes an
id for it, the user is 0, and the response sets the cookie. The
adapter gives them to every function of a request as `visitor` and
`user`, 32 lowercase hex digits, with `user` null for 0; a submitted
operation and a cron's run are given null for both (nobody's browser is
asking). An adapter refuses as a failure a request CALL with visitor 0,
a submitted operation or cron with a visitor, and a user with no
visitor.
Prefetch parameters `{ "source": "visitor" }` and
`{ "source": "user" }` are these ids as text (the user's as NULL when
0), written by the server into the params of a 1-RT `handle_render`.

`seed` is the operation's randomness: 32 bytes, the HMAC of the
operation's reference under the server's secret key, taken when the
operation starts. Every CALL of the operation carries the same seed; a
submitted operation and a cron's run have their own. The adapter gives every
function of the operation `random` (`req.random`,
`ctx.random`), which draws values from the seed by name: `id(name)`,
`int(name, n)`, `bytes(name, n)`. The derivation is fixed, and an
adapter must implement it exactly and pass
`packages/vectors/random_vectors.json`
(`src/dte/handler_random.zig`,
`docs/internal/decision-handler-random.md`). A seed of all zeros is
refused as a failure. Worker CALLs carry none.

`dispatch_page` and `dispatch_order` are the order of dispatch (protocol
20): a request whose `Engine-Request` header is `<page> <order>` (the
page as 32 lowercase hex digits, never zero; the order in decimal, 1 to
4,294,967,295, no leading zero) carries them in every CALL; a header
written any other way, or sent twice, makes the request invalid HTTP.
The order `0` (that one digit) is accepted and is no call: the engine's
own stream of a page and its reopenings send it, and the CALLs carry 0
for both. Both are 0 for a request without the header, a submitted operation, a
cron's run and a live page rendered again. The adapter gives every
function of the operation `call` (`req.call`, `ctx.call`):
`{ page, order }`, the page as 32 lowercase hex digits, or null for 0.
An adapter refuses as a failure a page without an order or an order
without a page, and either with visitor 0.

### handle_render CALL args

```
[context: 92 bytes]           — the operation's context (above)
[operation: u16 BE]           — Operation enum value
[id: 16 bytes LE]             — entity UUID (u128)
[route_len: u16 BE]           — 0 = no route section
[method: u8]                  — only if route_len > 0: 0=get 1=put 2=post 3=delete
[path: route_len - 1 bytes]   — only if route_len > 0: request target, query string included
[params_len: u16 BE]          — 0 exactly when route_len is 0
[params: params_len bytes]    — what the server gave its own prefetch queries
[body_len: u16 BE]
[body: body_len bytes]        — JSON, or nothing (body_len 0) for a cron's run
[packs_len: u16 BE]           — the bytes of the names that follow (protocol 30)
[packs: packs_len bytes]      — per name: [name_len: u8][name: name_len bytes]
[row_set_count: u8]
[row_sets: ...]               — prefetch results (may be 0)
```

A cron's run that takes this one trip has no data, and its body is
empty: `ctx.data` is then what it is for a route that gave none (`{}`).
The CALL of `frames.json` named "handle_render: no browser" is such a run.
A cron asked with `submitted_prefetch` first has the body `{}`.

`packs` are the files the server vouches for (`pack_fields.zig`): the
top-level fields of `body`, when it is a JSON object, whose whole value
is a name this server's key signed, in the body's order, each as the
server writes a name. At most `pack_fields_max` (8); a body with more
has its first 8 vouched and the rest are text. None when the project
packs nothing. The adapter gives `handle` a `ctx.packs` with a field
for each top-level string field of `ctx.data` (what `route` returned,
or the body of the second trip) that equals one of them: `name`, and
the `size`, `kind` and `public` the name itself says. Nothing else is a
file to a handle, whatever it looks like: the adapter has no key.

The route section says whether the handler's `route` still has to run.

- **Present (1-RT).** The server matched the route pattern and ran the
  prefetch queries itself; it has not run `route`. `body` is the
  request body as received. The adapter runs the operation's `route`
  on `method`, `path` and `body`. If it accepts, `handle` and `render`
  see the id and data that `route` returned (`ctx.data`: `{}` when it
  returned none, never the request body), exactly as they would after `route_prefetch`.

  The rows that follow were fetched before `route` ran, with
  parameters the server took from the request itself: the path's
  `:id`, fields of the raw body. `params` is what it used:

  ```
  [query_count: u8]
  per query: [param_count: u8][params: type tag + value, as in a row]
  ```

  Only `route` decides the id and data, so the adapter must work out
  the parameters the operation's queries call for from `route`'s
  result (the manifest lists them per operation, under `queries`) and
  compare them with `params`, byte for byte. If they differ, the rows
  are for the wrong parameters and must not reach `handle`: answer
  `rerouted` with this same operation's `route_prefetch` result. A
  field the data does not have (`undefined`) is not the NULL the server
  sent for it: the prefetch, run in its place, refuses the value, and
  the CALL fails. A field that is null is NULL. The
  server then runs the queries as declared and sends a second
  `handle_render`. A route that takes its id from the body is the
  usual case.

  If it returns null, answer `route_declined`, naming it (above): the
  request is refused.
  No other route is tried, here or for `route_prefetch`. The address
  alone decides which route a request is for: the one whose method and
  pattern match, and whose `:id`, if it has one, is an id. Where two
  match, fixed text wins over a parameter; the build refuses two of
  which neither wins. So order your table by the pattern's segments,
  one of fixed text counted twice, most first, and take the first that
  matches. Hold it to `packages/vectors/route_table_vectors.json`. When
  it finds another action than the CALL names, answer `failure`: your
  table is not the server's.

  An id is 32 lowercase hex digits once its dashes are removed. The
  server matches a route whose path's `:id` is anything else as not
  matching, and does not ask the sidecar. A `route` that returns
  anything else as its id (a string of other characters or another
  length, uppercase, 32 zeros, a value that is not a string) has refused
  the request, as if it had returned null: say so with `id_malformed`. Never pad, cut or read such an id
  as another: it is most often the client's, and names nothing. A
  `route` that returns no id (left out, or null) gives
  16 zero bytes: that is how no id is written in every frame, and a
  handler is given its language's nothing for it (`null`, `None`), never
  an id of zeros. 32 zeros written out are no id. An
  id written with a value that is nothing (`undefined`, the empty string,
  0, false) fails the CALL: read as no id, the action would run on none and say
  nothing.
- **Absent.** `route` already ran in a `route_prefetch` CALL (2-RT),
  or there is no route: a cron's run, or an operation a worker
  submitted (after `submitted_prefetch`). `id` and `body` are final.
  With visitor 0 nothing is rendered: the adapter does not call
  `render`, and answers no page.

### handle_render RESULT data

```
[status_len: u16 BE]
[status: status_len bytes]    — status string (e.g., "ok", "not_found")
[session: u8]                 — 0=none, 1=sign in, 2=sign out, 3=revoke, 4=revoke and sign in
[user: 16 bytes LE]           — only after 1, 3 and 4: the user it is about, never 0
[keep: u8]                    — 1: a refusal keeps its writes and dispatches; else 0
[write_count: u8]
[rows: ...]                   — write_count × { u8 kind (0 unstated, 1 exactly, 2 any), u32 BE rows }
[writes: ...]                 — write_count × { u16 sql_len, sql, u8 param_count, params }
[dispatch_count: u8]
[dispatches: ...]             — dispatch_count × { u8 name_len, name, u16 args_len, args }
[delete_count: u8]            — 0 to pack_deletes_max (16) (protocol 31)
[deletes: ...]                — delete_count × { u8 name_len, name }: the packed files it deletes
[item_count: u8]              — 0 to items_max (16)
[items: ...]                  — item_count × { u8 kind, u32 BE len, len bytes }
                                kind: 1 html, 2 js, 3 signals, 4 append, 5 prepend, 6 before,
                                7 after (each: selector, LF, markup), 8 remove (selector),
                                9 pack (name, LF, the name it is saved under or nothing)
```

Nothing follows the last item. The items are what `render` wrote on
`page`, one per call, in the order of the calls (`page.html` an html
item, `page.html(markup, { append: selector })` and its kin
`prepend`, `before` and `after` a placement of that kind,
`page.remove(selector)` a remove item, `page.run` a js item,
`page.sig` a signals item, `page.pack` a pack item; protocol 29). A `render`
that writes nothing, or that returns a value (a string, a list, an
object, null, a number), fails its request, as a promise does: answer
`failure`. Never make a page of it (`[object Object]`, an empty
page). A `render` that is not
run (a cron's run, a submitted operation, visitor 0) answers no items.

Each item is valid UTF-8. An html item is markup with no control byte
but TAB, LF and CR. A js or signals item is one line of JSON with no
control byte and no `<` (written `\u003c`), nested at most
`json_depth_max` (16) deep, the item's own object counted: a js item is
`{"code":"...","values":{...}}`, each member once, its names written
without escapes; a signals item is an object of names to `true`,
`false`, a number or a string. An html item that is a whole document
(it begins, after whitespace, with `<!doctype` or `<html`, in any case)
is the only html item of its list. A placement is its selector, one
line feed, then its markup, held to html's rules; a remove item is its
selector alone. A selector is 1 to `selector_max` (256) bytes with no
control byte; what it says is the browser's to read. A pack item is
the only item of its list: the name of a packed file
(`/engine-pack/...`, written by `src/dte/pack_name.zig`, whose
vectors are `packages/vectors/pack_name_vectors.json`), one line feed,
then the name to save the file under, or nothing for a file that is
shown: a file's name in UTF-8, at most `pack_download_max` (100) bytes,
with no control byte, `/` or `\`. The markup of
html items and placements together is held to `page_max`. The server checks all of this
before any write is applied and refuses the answer whole, as a broken
protocol, when an item is not what it says.

What the server sends depends on who asked
(`docs/plans/client-travel.md`, sections 3 to 5):

- **The browser's engine** (a request with `Engine-Request` and the
  server's own `Engine-Build`): the list whole, as one `answer` event,
  every item in its order and apart from the others. A page of the
  engine (a navigation of an operation the project lists among its
  engine's pages): the html items joined, the script of the answer
  appended (its js and signals items, the build and the list's sum,
  `live` for a live page) and the page's script policy in a header.
  A navigation's document is the page whole, with nothing yet to place
  into: an answer to one with a placement or a remove fails, nothing
  applied (cause `items_unplaceable`). A
  live page's stream: each render one `answer` event, nothing sent when
  the list's sum is the last one's.
- **A navigation of a page that does not use the engine**: the html
  items joined in order, held to `page_max`. It cannot deliver a js,
  signals, placement or remove item: an answer with one fails before
  the commit, nothing applied (the failure page, which says the page
  needs its script; cause `items_undeliverable`), and the sidecar is
  kept.
- **A file** (a pack item), to either kind of navigation: `302 Found`
  to the file's own address, good for five minutes. To the engine, or
  when the name is none of the server's, the answer fails before the
  commit, nothing applied (cause `pack_not_shown`), and the sidecar is
  kept.

The engine's answer is measured on the items before any write is
applied: one over the largest buffer the server answers from (131,072
bytes with its headers) is refused, nothing applied, and the browser is
told it failed; a live page's document must also fit as an event of its
stream. It is a broken protocol only when its html is over `page_max`,
which the adapter refuses at the call.

An engine request of another build, or of none, is told its page is out
of date before any route runs: no CALL is sent. One that no route takes
is told "This could not be done".

`dispatch_count` and `delete_count` are required, 0 when there are none. The server reads
the answer whole and refuses it whole, nothing applied, when it is cut
short or over a limit: more than `writes_max` writes, SQL that is empty
or over `sql_max`, a dispatch section that breaks the rules under
[Dispatch serialization](#dispatch-serialization-in-handle_render-result),
more than `pack_deletes_max` deleted files, one whose name is empty or
over `pack_name_max`, or a page over what its response carries (`page_max`). Nothing is cut.
The client gets the framework's failure page: "nothing was changed,
trying again will not help" for an answer cut short or over a limit;
"nothing was changed, please try again" when the server lacks room
now (no room among the dispatches waiting, no large response buffer
free). The handle of an operation a worker's run submitted (its
handle_render CALL has no visitor and is not a cron's) dispatches at
most `submitted_dispatches_max`: one with more is a violation. It is
never refused for room: the one it dispatches takes the place of the
run's dispatch, which its commit resolves.
An adapter should refuse the same at the handler's call, so that the
developer sees the limit where their code met it.

Each write's rows are what its handle said in the write's options
(`{ rows: 1 }` in TypeScript): kind 1 and the count, kind 2 for `"any"`,
kind 0 when it said nothing (a plain `INSERT`). The server compares a count of kind 1 with SQLite's count of
the rows the statement changed, in the transaction; a difference fails
the operation, nothing applied, like a write SQLite refuses (cause
`write_rows_unexpected`, its text the count expected and the count found). A
kind past 2, or a count beside kind 0 or 2, breaks the protocol.

A status other than `ok` is a refusal, and a refusal changes nothing:
an answer that refuses with writes or dispatches and a keep byte of 0
fails, none of them applied (the failure page, "nothing was changed",
cause `refusal_unkept` in the failure record). The handle said its
refusal keeps them with `keep: true` beside its status; the keep byte
is then 1. A keep byte other than 0 or 1, or 1 beside an `ok` that is one of the
operation's statuses, breaks the protocol; beside a status the operation
does not have, the keep byte says nothing. The adapter sends what the handle returned, and the build
refuses the handle that can answer this (`write_before_refusal`).

The status is one the build read in the operation's handle: its
`statuses` in the manifest, `ok` always among them. Any other fails the
operation, nothing of the answer applied (cause `status_unknown`). An
adapter holds the handle to the same list before it runs the render:
for a status not on it, it renders nothing and sends the status alone,
with no session change, writes, dispatches or items, so that the server
records why. A handle that returns no status, or an empty one, has
failed: the adapter answers with the failure flag, never with `ok`.

The answer to a GET only reads: one with writes, dispatches, deleted
files or a session change of any kind fails, nothing applied (cause
`get_writes`). The adapter does not
know a request's method here, and sends what the handle answered.

The session part changes who is signed in:

| Session | Value | A user follows | What it does | With no browser |
|---|---|---|---|---|
| none | 0 | no | nothing | allowed |
| sign in | 1 | yes | signs this browser in as the user | refused |
| sign out | 2 | no | signs this browser out | refused |
| revoke | 3 | yes | ends every session of the user, on every browser | allowed |
| revoke and sign in | 4 | yes | the same, then signs this browser in as the user | refused |

A revoke makes every cookie of the user issued until then name nobody;
the cookie of a sign-in with it is issued after that.

An operation with no browser is a submitted operation or a cron's run.
The server sets the cookie only once the answer's writes have committed
and the page is sent (or the page that says the writes were saved but
not shown), with the same visitor and the new user (0 after a sign-out).
A revoke is written in the transaction of the answer's writes. After a
plain revoke this browser's cookie changes only when the user is the one
signed in on it. A session byte past 4, a user of 0 after 1, 3 or 4, and
a change the last column refuses are a broken protocol. A revoke from an
operation that does not write fails, nothing applied, as a write from one
does, and is no broken protocol.

An answer that does not parse, or is over one of these limits, breaks
the protocol: after its request is answered the server closes the
sidecar's control socket and kills its process group (SIGKILL; a
server that started its sidecars, by the id the process paired with),
and its supervisor starts another (requests still waiting on it are told nothing was changed,
please try again). So an adapter must refuse at the call everything
the server would refuse here. These refusals do not close the
connection, because an adapter cannot always see them coming: a
dispatch naming no worker, a GET that writes, a status not on its list,
writes, dispatches, deleted files or a revoke from an operation that does
not write, and an answer to the engine whose html is within
`page_max` and does not fit once encoded (each line of it is a data line
of its own, 8 bytes more per line break). The same holds for a route result: one that does not parse
or whose declarations are over a limit closes the connection; a route
body over `body_max` does not. So does a `route_declined` or `rerouted`
answer to a CALL that carried no route.

### submitted_prefetch CALL args

A worker's run has ended, and the server submits an ordinary
operation for it: the operation the worker named, or the worker's
failure operation. A cron whose prefetch computes a parameter is asked
the same way, with id 0 and the body `{}`. This is the first of two trips, as `route_prefetch`
is for a request, with no route: run the operation's `prefetch` on the
id and data given (the body, as the handlers' `ctx.data`).

```
[context: 92 bytes]           — this operation's context (above): its own time and seed, visitor and user 0
[operation: u16 BE]           — the named or failure operation, or the cron
[id: 16 bytes LE]             — the id the worker named, or the one that was dispatched; 0 for a cron
[body_len: u16 BE]
[body: body_len bytes]        — JSON: the data the worker named, or { worker, ended, reason, data[, named] }
```

An adapter refuses an operation that no worker can submit (the
generated table's targets) and that is not a cron. For a failure operation the body is

```
{"worker":"<worker's name>","ended":"<threw|no_answer|operation_failed>","reason":"<why, in words>","data":<the dispatched JSON>}
```

and, when `ended` is `operation_failed`, with what the run named before
the closing brace:

```
,"named":{"operation":"<its name>","id":"<32 hex>","data":<the JSON the worker gave>}
```

`reason` (protocol 28) is never empty and at most 1,024 bytes: the text
and place of the failure the run answered, or what the server says of a
run that answered none. In all the body is
at most `worker_failure_body_max` (9,652) bytes. The server sizes a
project's message for it, whatever the project's `body_max`; both
JSON parts were checked to be JSON where they entered the server. The
same operation may be sent more than once (it did not commit, and was
not refused): an adapter does nothing differently.

The RESULT, with the success flag, is the declarations part of a
`route_prefetch` RESULT and nothing before it:

```
[query_count: u8]
[queries: ...]                — query_count × { mode:1, sql_len:2, sql, param_count:1, params }
[key_count: u8]
[keys: ...]                   — key_count × { key_len:1, key_bytes, mode:1 }
```

A query of mode 0 (`db.query`) is for one row: when the server finds a
second, the operation fails and its handle is not called, here and
after a `route_prefetch` (cause `query_several_rows` in the failure
record, naming the query by its key).

With the failure flag, a text for the server's log: the operation did
not commit. `route_declined` and `rerouted` break the protocol here.
The server runs the queries and sends `handle_render` with no route
section and visitor 0: run `handle`, not `render`. Its RESULT is a
`handle_render` RESULT with no page; its dispatches are taken as any
handle's.

Until protocol 16 this function index (6) was `worker_completion`,
which ran a worker's own `handle` with the worker's outcome. It is
gone with that `handle`.

### route_prefetch CALL args (2-RT first half)

```
[context: 92 bytes]           — the operation's context (above): the second CALL carries the same
[method: u8]                  — 0=GET, 1=PUT, 2=POST, 3=DELETE
[path_len: u16 BE]
[path: path_len bytes]
[body_len: u16 BE]
[body: body_len bytes]        — raw request body
```

### route_prefetch RESULT data (2-RT first half)

```
[operation: u16 BE]
[id: 16 bytes LE]
[body_len: u16 BE]
[body: body_len bytes]        — JSON body (may differ from request body)
[query_count: u8]
[queries: ...]                — query_count × { mode:1, sql_len:2, sql, param_count:1, params }
[key_count: u8]
[keys: ...]                   — key_count × { key_len:1, key_bytes, mode:1 }
```

The queries are in the order the handler's `prefetch` made them, and
`keys[i]` is the name it returned `queries[i]` under: one key per
query. The server runs the queries in that order and sends the row
sets back in it. A prefetch declares the same queries, under the same
names, on every request (the build's manifest lists them, `keys` on
the prefetch annotation); an adapter refuses a prefetch that returns a
promise or anything that is not one of its queries, and answers
`failure`.

## Worker Dispatch

The worker SHM uses the frames, the slot layout and rule H of the
request SHM (above). Only worker processes (READY `role` 2) poll it.
A run is one hand-off: the server publishes its CALL under an
assignment `g`, the process holds the slot until it stores `done = g`,
and in between the two sides take turns for the run's queries.
Differences:

- **Slot count**: `worker_processes_max` (16), one for each worker
  process there can be; read it from the region header.
- **CALL**: server sends worker function name + args (the id and the
  body the handler dispatched).
- **One run per process.** The server gives a worker process a CALL
  only when it runs none, so at most one slot is assigned to a process
  at a time. A process that takes a second while it runs one has met a
  broken server: it exits.
- **Turns.** Inside a run the slot passes back and forth by two more
  words, each compared for equality alone. The run's k-th QUERY (k
  from 1) is the exchange `g + k`, and `g + 1` to `g + 65` never meet
  another assignment's (the step is 128).
- **RESULT**: ends the run: written in `response`, then `done = g`.
- **Maximum QUERY round-trips**: 64 per run (`worker_queries_max`).
  The 65th is answered as a query that could not run, the database is
  not asked, and the run has failed and is stopped: whatever it sends
  after that is not read.
- **A second row** of a single-row QUERY (mode 0) fails it: it is
  answered as a query that could not run, as a prefetch's would be.

**A worker's query** (`k` counts from 1). One QUERY of a run stands at
a time: the k-th is handed over only as the first, or once the
(k-1)-th's answer has been taken. A worker that starts several queries
at once has them handed over one after another, in the order it asked
them (the TypeScript adapter queues them; the core refuses a QUERY out
of turn).

1. The process loads `cancel`. If it is `g`, the query is refused
   ("stopped"), and nothing is stored.
2. It writes the QUERY into `response`, sets `response_len`, and
   stores `turn = g + k`. The turn is the server's:
   it neither writes nor reads the areas until it is handed back. Nor
   does it finish while the QUERY stands, unless the run was stopped:
   a function that returns before its query's answer finishes once the
   answer comes, and a query it asked after that one is refused.
3. It waits, loading `cancel` and `reply`. `cancel == g`: the query is
   refused ("stopped"). `reply == g + k`: it copies `request_len` bytes
   of `request` into memory of its own and checks the length, the
   tag QUERY_RESULT, the run's request id and the query's id on the
   copy; the rows are read from the copy. The turn is its own again.

**The server, on a run whose process has not stored `done`**: it loads
`turn`. Equal to `g + k` for the next `k` it expects, it copies the
QUERY out of `response`, checks it on the copy, runs it, writes the
QUERY_RESULT into `request` with its length, and stores
`reply = g + k`, last. A turn handed over with no QUERY of the run in
`response` (its length, tag, request id or payload wrong) is not
answered: the run fails at once, and is stopped.

### Worker QUERY sequence diagram

```
Server                              Worker process (worker slot N)
  │                                    │
  ├─── CALL ──────────────────────────►│  server: request, len, owner = W,
  │                                    │  assignment = g
  │                                    │  process: assignment, owner, assignment
  │                                    │  again: its own; copies, checks; runs
  │                                    │
  │                                    │  worker calls db.query(sql, [params])
  │◄── QUERY ─────────────────────────┤  process: cancel is not g; response,
  │                                    │  len; turn = g + 1
  │    server loads turn g + 1         │
  │    copies, checks, runs the SQL    │
  │                                    │
  ├─── QUERY_RESULT ──────────────────►│  server: request, len; reply = g + 1
  │                                    │  process loads reply g + 1: copies,
  │                                    │  checks, reads its rows
  │                                    │
  │                                    │  (repeat: g + 2, g + 3, ...)
  │                                    │
  │                                    │  worker function returns
  │◄── RESULT ────────────────────────┤  process: response, len; done = g
  │                                    │
  │    server loads done g: copies,    │
  │    checks, the run has ended;      │
  │    assignment = 0                  │
```

When a process ends with a worker running, the run ends `no_answer`
and the server submits the worker's failure operation. The worker is
not given to another process, and the slot is given to no other run
until that process is reaped. A process that stored `done = g` before
it ended finished its run: its RESULT is read and the run ends as it
answered, and the slot is free at once.

**Stopping a run.** At a run's deadline, or when it asks one query
too many, the server stores `cancel = g`, one store. That is the
signal: the adapter aborts the run's `AbortSignal` (`ctx.signal`) and
refuses its queries, a QUERY standing among them, whose wait ends on
`cancel`. There is no timer in the adapter and no timeout on the wire.
When the function has returned, the adapter finishes with nothing
(`response_len` 0, `done = g`); a process that saw `reply`
before `cancel` and finished with its RESULT has that RESULT go
unread all the same. A process that took the CALL only after the stop
finishes with nothing as it takes it, and runs nothing. From the stop on the server
reads `done` alone: nothing in `response` is read, and `done == g`
frees the slot and the process. If `done` does not come within
`worker_stop_grace_ms` (the same 5 seconds as a request's time limit),
the server kills the process and starts another; the slot comes back
at its reap. Until one of the two, the slot is given to no other run
and the process to no other worker.

What is stored, and in what order, decides everything: the adapter
never stores `assignment`, `owner`, `cancel` or `reply`, stores `turn`
only for the k it is on, and stores `done` once, last.

### Worker CALL args

```
[tag: 0x10]
[request_id: u64 BE]
[name_len: u16 BE]
[name: bytes]                 — worker function name (e.g., "charge_payment")
[args: remaining bytes]       — as dispatched: [id: 16 bytes LE][body: JSON]
```

The worker function is given the id and the parsed data (`ctx.id`,
`ctx.data`) and the run's `AbortSignal` (`ctx.signal`). No time: a
worker runs outside any operation, and its CALL is not one.

### Worker RESULT data

After the RESULT's tag and request id:

```
success  [flag: 0x00][operation: u16 BE]
         operation == 0: nothing follows. The run named no operation, and has failed.
         operation != 0: [id: 16 bytes LE][data: JSON, 2 to worker_result_max bytes]
failure  [flag: 0x01][class: u8]
         [place_len: u16 BE][place: 0 to failure_place_max bytes]
         [text_len: u16 BE][text: 0 to failure_text_max bytes]
```

A run that returned and named no operation has failed: the server takes
operation 0 as a failure of class `threw` with the text "returned without
naming an action", and the failure operation runs. An adapter says it
itself, as a failure with those words and the worker's place; the server
takes operation 0 for one that did not. Before 2027-01-01 it was a run
that was done, and the bytes are the same.

`operation` is the value of the operation the worker named with
`action.x(id, data)`, as a CALL carries one. The server checks that
it names an operation and one this worker's source names; a RESULT
that fails either check, or does not parse (bytes after operation 0,
data under 2 bytes, over the limit or not JSON, a flag that is neither,
a failure not of this layout), fails the run as `threw`, with the cause
`answer_violation`, and its process is replaced. With the failure
flag, what follows is a failure as a request's is: its class (`threw`,
`assertion`, `limit`, `call_unreadable`), its place and its text: the
worker threw, an assertion failed, the adapter
refused a limit or what the worker did (a second `operation` call, a
throw after one, a returned value). The class goes into the failure
record; the failure operation is told `ended: "threw"` for each, and
the text and place as its `reason`. After a failure the
process takes its next run, or says it is leaving before it finishes
with the failure (`sidecar_leave`) and exits. `route_declined` and `rerouted` break
the protocol. `packages/vectors/worker_result_vectors.json` holds
frames and their meaning for testing an implementation.

### Dispatch serialization (in handle_render RESULT)

When a handler calls `worker.xxx(id, data)`, the dispatch is
serialized in the handle_render RESULT's dispatch section:

```
[dispatch_count: u8]
[dispatches: dispatch_count × {
  name_len: u8
  name: name_len bytes        — worker function name
  args_len: u16 BE
  args: args_len bytes         — [id: 16 bytes LE][body: JSON]
}]
```

`id` is the entity the work is about, in the encoding of the
handle_render CALL's `id`. The worker receives it, and so does its
failure operation, whatever the run ended with.

The server refuses the whole RESULT (the client gets the failure page
saying trying again will not help, no write is
applied, nothing is logged) when the section is not exactly this:

- more than 4 dispatches;
- a name that is empty or longer than 64 bytes, or args longer than
  4096 bytes or shorter than the 16 bytes of the id;
- an entry that is cut short;
- a body, the args after the id, that is not JSON;
- a name that is not one of the project's workers (an operation with a
  `[worker]` phase).

## Row Set Format

Returned in QUERY_RESULT and in handle_render CALL row sets.

```
[column_count: u16 BE]
[columns: column_count × {
  name_len: u16 BE
  name: name_len bytes
}]
[row_count: u32 BE]
[rows: row_count × {
  values: column_count × {
    type_tag: u8               — TypeTag enum value
    value: the bytes the tag gives it (see Type Tags)
  }
}]
```

A column has no type of its own: read each value by its own tag.

## Replay's pipe

`kissly replay` gives recorded CALLs to the project's handlers again, and
`kissly check` plays the project's tests on them. Neither uses shared
memory or the control socket. Both start the handlers' process with a
pipe each way, and an adapter has a second way to start, for them:

- **How it is started.** By `sh -c <command>`, in the project's folder.
  The command of a TypeScript project is `exec node
  --enable-source-maps framework/node/js/bin/framework-replay.js`; `kissly replay
  --handlers=<command>` takes another. Begin it with `exec`, so that the
  handlers' process is the one started, and ends with it. `SHM`, `SOCK`,
  `FRAMEWORK_ROLE` and `FRAMEWORK_PROCESS` are not part of this start.
- **In and out.** CALLs come on standard input. Answers go to the
  descriptor whose number, in decimal, is in `FRAMEWORK_REPLAY_FD`, open
  already and 3 or more. Standard output is the handlers' own: what they
  print goes there, and never a frame.
- **A frame**, both ways, is `[len: u32 LE][frame]`, `len` the bytes of
  the frame alone, at most `frame_max`. There is no CRC. The length is
  little-endian here, and big-endian on the control socket.
- **READY first.** The first frame the process writes is the READY
  payload of [READY handshake](#ready-handshake), all `ready_frame_size`
  (48) bytes, before it reads a CALL. `role` is 1, `requests`; `process`
  is 1: no server is there to give one. The version and the
  `registry_checksum` must be the server's. Replay does not compare
  `build_digest`; `check` holds it to the build it plays.
  `handlers_fingerprint` is made as the live process makes it: replay
  compares it with the record's. It is never 0 here or on the control
  socket, because 0 in a record says that it is not known: one whose hash
  comes to 0 is said as 1.
- **Then one answer for each CALL**, in order: the frame that came is a
  CALL whole, tag, request id, name and args, and the frame that goes
  back is its RESULT whole, with the same request id. The next CALL is
  sent only when the answer has arrived, so flush each answer (and the
  READY) before reading again: one left in a buffer stops both sides.
  The CALLs are `handle_render`, `route_prefetch` and
  `submitted_prefetch`. A worker's CALL never comes here.
- **The same answer.** Answer with the code the live process answers
  with. Replay compares the bytes with the recorded ones, and `check`
  asks a second process the same and compares: the same CALL gives the
  same bytes. A failure is an answer like any other, and the process
  goes on to the next CALL.
- **The end.** When standard input ends between two frames, the process
  exits with 0. Do not wait for anything else: replay waits for the
  process to end. An input that ends inside a frame, or a length over
  `frame_max`, is an error. A process that cannot load the handlers
  writes why to standard error and exits with 2, with no READY.
- **Time.** Replay gives the READY 10 seconds and each answer 10 seconds
  (with `--all`, both together, each CALL in a process of its own), and
  no limit under a debugger. `check` gives each 30 seconds. A process
  that is late is killed, and `--all` and `check` end every process with
  a kill: keep nothing for the end.

Under `check` three more variables may be set. An adapter that reads none
of them still answers every CALL:

- `FRAMEWORK_ASSERTS_SEEN` names a file. Before each answer goes, add to
  it the place of each `assert` that ran and was not told before, a line
  each (`src/buy.ts:14:3`).
- `FRAMEWORK_REPLAY_QUIET` is `1`: do not print why a CALL failed. What
  the handlers print is still printed.
- `FRAMEWORK_LEFT_PROMISE_FAILS` is `1`: work a handler left running that
  failed is a failure of its CALL, class `threw`. It is part of the
  TypeScript project's own command.

`check` runs a worker's own code in another process, by another exchange:
the next section.

## A worker's own code, under `check`

`kissly check` runs the function of each worker that a test starts,
against a service that fails in several ways (`src/check_worker_code.zig`).
For that an adapter with workers has a third way to start: the command
`worker` of its `adapter.json`. It runs the same function, with the same
rules for the action it names, as a worker process beside a server.

- **How it is started.** By `sh -c <command>`, in the project's folder, in
  a process that reaches no network but the one `check` plays, with `PATH`
  and `HOME` of the developer's environment and nothing else of it. `SHM`,
  `SOCK`, `FRAMEWORK_ROLE` and `FRAMEWORK_PROCESS` are not part of it.
- **In and out.** One JSON object a line, both ways, each ended by a
  newline. Commands come on standard input. What the process says goes to
  the descriptor whose number, in decimal, is in `FRAMEWORK_WORKER_RUN_FD`.
  Standard output is thrown away, and standard error is shown to the
  developer.
- **The time.** `FRAMEWORK_WORKER_RUN_NOW` is the time the test has, in
  milliseconds since 1970, for a process whose handlers' clock can be set.

What the process is told:

| Line | What it is |
|---|---|
| `{"run":{"worker":"<name>","id":"<32 hex>","data":"<JSON, as text>","now":<ms>,"timeout":<ms>}}` | One run. The next comes only after this one's end |
| `{"answer":{"ok":true,"rows":"<hex>"}}` | To the query that waits: one row set, as in a QUERY_RESULT |
| `{"answer":{"ok":false,"text":"<why>"}}` | The query failed |
| `{"abort":true}` | The run took longer than `check` waits: stop it |
| `{"quiet":{"question":<n>,"activity":<n>}}` | To `idle` alone |

What it says:

| Line | What it is |
|---|---|
| `{"ready":true}` | The project is loaded; within 30 seconds |
| `{"load_failed":"<why>"}` | In place of `ready`; the process then exits with 2 |
| `{"query":{"mode":"query","sql":"...","count":<n>,"params":"<hex>"}}` | A read; `mode` is `query` or `queryAll`, and `params` its `count` parameters as in a QUERY. One waits at a time |
| `{"file":"pack"}` | The worker asked for a file (`pack` or `unpack`). `check` has none to give: the process fails the call in words and is sent no answer |
| `{"end":{"kind":"named","action":"<name>","data":"<JSON, as text>"}}` | The run named its action |
| `{"end":{"kind":"none"}}` | It named none |
| `{"end":{"kind":"threw","text":"<why>"}}` | It failed |
| `{"settled":true}` | After `end`: nothing the run sent is still on its way. Without it `check` waits a second |

Three more are for a language whose clock the process can move, and no
other has to say them: `{"idle":<n>}` (the worker only waits; `n` is new
each time), answered with `quiet` and the same `n`; told the same
`activity` twice, the process moves the clock to its next timer.
`{"aborted":true}` says that the worker's own timeout passed by that clock,
and `{"waits":<ms>}` that it began a wait after that. An adapter that says
none of them passes over a `quiet`.

A line that is none of these ends the process's part: `check` takes it as
lost. The process exits when its standard input ends, and a run that ends
it is seen as a worker that ended its process. Both adapters there are
have it in one file (`packages/ts/src/worker_run.ts`,
`packages/zig/src/worker_run.zig`).

## Constants

| Name | Value | Description |
|------|-------|-------------|
| `frame_max` | 262144 (256 KB) | Maximum payload per slot |
| `protocol_version` | 32 | Sent in READY; the server refuses any other |
| `ready_frame_size` | 48 | READY payload, its `role` last |
| `operation_context_size` | 92 | The operation's time, visitor, user, seed and order of dispatch that begin the args of route_prefetch, handle_render and submitted_prefetch |
| `session_user_size` | 16 | The user a handle answer's sign-in names |
| `pipeline_slots_max` | 4 (default) | Request SHM slot count: read it from the region header |
| `worker_processes_max` | 16 | Max worker processes ready at once, and the worker SHM slot count |
| `worker_stop_grace_ms` | 5000 | After a run's deadline, how long its process has to answer before it is killed |
| `worker_queries_max` | 64 | Max QUERY round-trips per worker |
| `worker_name_max` | 64 | Max worker function name length |
| `dispatches_per_handle_max` | 4 | Max dispatches in one RESULT |
| `submitted_dispatches_max` | 1 | Max dispatches in the RESULT of an operation a worker's run submitted (the one it named, or its failure operation): it takes that run's place |
| `worker_args_max` | 4096 | Max dispatch args: the 16-byte id and the JSON body |
| `worker_result_max` | 4096 | Max data of the operation a worker names (JSON) |
| `worker_failure_body_max` | 9652 | Max body of a failure operation: the dispatched JSON, the worker's name, why the run failed, what its run named and the envelopes |
| `failure_text_max` | 1024 | Max text of a failure |
| `failure_place_max` | 512 | Max place of a failure |
| `query_failure_text_max` | 256 | Max reason a worker's query did not run |
| `declined_id_max` | 64 | Max bytes sent of the id a declined route gave |
| `sql_max` | 4096 | Max SQL of one statement, at least 1 byte: a write, a prefetch query, a worker query |
| `parameters_max` | 255 | Max parameters of one statement |
| `writes_max` | 21 | Max writes in one handle answer |
| `queries_max` | 16 | Max queries a prefetch declares |
| `declarations_max` | 131072 (128 KiB) | Max encoded queries and keys of a route_prefetch RESULT |
| `cell_value_max` | 65535 | Max text or blob value, in a row or a parameter |
| `columns_max` | 32 | Max columns of a row set |
| `column_name_max` | 128 | Max column name length |
| `body_max_default` | 4096 | A route body's limit unless the project sets `body_max` (1,024 to 65,535) in `.framework` |
| `items_max` | 16 | Max items of a render's list in one handle answer |
| `pack_deletes_max` | 16 | Max packed files one handle answer deletes |
| `json_depth_max` | 16 | Max nesting of a js or signals item, its own object counted |
| `selector_max` | 256 | Max selector of a placement or a remove item, in bytes |
| `pack_download_max` | 100 | Max name a packed file is saved under, in bytes |
| `max_route_params` | 4 | Max parameters of one route, in its path and its query together; a route with more is a build error |
| `page_max` | 130320 | Max page of a response: the page of one line every form of answer carries from a large buffer (a full page 130,560, the engine's event 130,586, its live document 130,320); over a connection's own buffer it borrows a large one, refused when none is free. A page of many lines, or a live page's over a stream's event, can still be refused as the render's failure |

Take these from `constants` in `packages/vectors/primitives.json` (the
TypeScript SDK reads them from its generated `protocol_generated.ts`),
not from this table. Five of them are not in that file
(`max_route_params` is the build's, `src/dte/parse.zig`):
`session_user_size`, `pipeline_slots_max`, `worker_stop_grace_ms`,
`parameters_max` and `max_route_params`. A test holds every other row of
the table to the file (`src/protocol_page_test.zig`).

## What the server refuses, whatever an adapter does

These are the server's own rules. No adapter can get round them, so
they are not an adapter's to meet, and the adapter kit
(`packages/kit/rules.json`) does not list them: the server's tests hold
them. Each names the code that refuses.

| Rule | Refused by |
|---|---|
| READY states the protocol's number; a process that states another is refused | `src/dte/server_processes.zig`, `sidecar_on_ready_frame` |
| READY states the registry's checksum and the build's digest; a process of another build is refused | `src/dte/server_processes.zig`, `sidecar_ready_refused` |
| An answer that does not parse is refused whole, and nothing of it is applied | `src/dte/sidecar_answer.zig`, `parse_handle_answer`, `parse_route_result`, `parse_submitted_prefetch` |
| An answer over a limit (writes, SQL, items, a page) is refused whole | `src/dte/sidecar_answer.zig`, `parse_writes_section_into_slot`, `items_read` |
| A status the build does not know fails the operation, nothing applied | `src/dte/sidecar_answer.zig`, `parse_handle_answer` (cause `status_unknown`) |
| A CALL not answered in its time is given up, and the process the server started is ended | `src/dte/server.zig`, `timeout_sidecar_response` |
| A read that answers with writes, dispatches or a session change is refused, nothing applied | `src/dte/sidecar_answer.zig`, `get_refusal` |
| SQL that names the framework's own tables is denied | `src/dte/authorizer.zig`, `denied` |

## Reading a request's target and body

What `route` is given of a request, the same in every language.

- **The path and the body are text.** Their bytes are read as UTF-8, and
  each sequence that is not UTF-8 becomes U+FFFD (the WHATWG decoder's
  rule: the longest valid start of a sequence is replaced as one). A
  byte order mark at the start is kept.
- **A path's parameters are given as they were sent.** `%20` in a
  segment is those three characters; nothing in the path is
  percent-decoded.
- **A `// query` parameter** is read from what follows the first `?`, in
  two steps. First the raw bytes are read as UTF-8, as above. Then one
  leading `?` is dropped and the text is split on `&`, empty parts
  skipped; a part is a name up to its first `=` and the value after it,
  or the whole part and an empty value. In each, `+` is a space and
  `%` with two hex digits is the byte they name (any other `%` is
  itself); the bytes that gives are read as UTF-8 the same way. The
  value of a name is its first part's; a name with no part is not given.
- **A raw byte of 0x80 or above in a query is read, never refused**, by
  the first step. So a character written half raw and half as an escape
  (raw `C3`, then `%a9`) is two U+FFFD, not one character.
- **A query parameter with the name of a path's takes its place.**

The cases are `packages/vectors/query_param_vectors.json`: 1,088
queries, 195 of them with a raw high byte. The server reads a query
itself only when every byte is ASCII (`src/dte/query_string.zig`); any
other goes to the adapter on two trips. The path stays as the server
parses it (`src/dte/http.zig`: no control byte, no space; a byte of
0x80 or above is let through).

## Not ruled yet

Where two adapters differ and no rule here decides, neither is wrong:
the rule is owed to this page. Nothing is open today.

## Implementing an Adapter

Build an adapter on the core ([The core as a library](#the-core-as-a-library)):
link `libsidecar_core.a` and call it as `packages/core/sidecar_core.h`
says. The core opens the shared memory, connects to the control socket,
sends READY, and does the process side of rule H. The adapter reads
frames, runs the handlers and builds answers, all in its own memory. The
library is for Linux.

`packages/core/serve.c` is the steps below as one program, for requests and
for a worker, which the transfer test compiles and runs. What an adapter
has to show is in `packages/kit/ADAPTER.md`.

With the core, an adapter:

1. **Compares the numbers** it was generated for with
   `sidecar_about_read`.
2. **Opens** with `sidecar_open`, before the handlers and their libraries
   load, and makes a frame with `sidecar_frame_open`. The open is refused
   when `SHM`, `SOCK`, `FRAMEWORK_ROLE` or `FRAMEWORK_PROCESS` is not
   set: whoever starts a process for a server with `--sidecar` sets all
   four, the last to 64 random bits in decimal, not 0. The adapter keeps
   the socket itself only if it must: then `sidecar_open_region`, and
   READY and the end of the server are its own work.
3. **Loads the handlers, then says READY** with `sidecar_ready`: the
   registry's checksum, the handlers' fingerprint and the build's digest
   (see [READY handshake](#ready-handshake)). One that cannot load them
   exits without it.
4. **Takes CALLs** with `sidecar_take`. After `NONE` it waits as
   `idle_ms` says, with `sidecar_wait` or with `sidecar_wait_arm` and its
   own event loop, and takes again.
5. **Answers three CALLs, in a process of requests**, each with one
   `sidecar_finish` of the whole RESULT:
   - `handle_render` (name = "handle_render") — run `handle` and
     `render`; first run `route` when the CALL carries a route section.
   - `route_prefetch` (name = "route_prefetch") — 2-RT first half: run
     the route the address is for, answer `route_declined` if there is
     none or it does not accept.
     A route whose id is not one has not accepted (see
     [handle_render CALL args](#handle_render-call-args)).
   - `submitted_prefetch` (name = "submitted_prefetch") — the first
     trip of an operation a worker submitted, or of a cron: run its
     `prefetch`.
6. **Runs workers, in a worker process** (`FRAMEWORK_ROLE=worker`), one
   run at a time. A CALL names the worker function. Each query is a
   `sidecar_query`, then `sidecar_reply` until it is no longer `WAITING`.
   The RESULT names the operation. The adapter asks `sidecar_stopped`
   while the run is on; a stopped run finishes with no bytes (taken
   whether or not a QUERY of it stands), waits until
   `sidecar_collected` says `OK`, and the process exits. A process that
   exits after a run that failed calls `sidecar_leave` first, then
   `sidecar_finish` with the failure, and does not wait.
7. **Exits when the core says `ENDED`.** The server is gone or has
   refused the READY, and nothing more will arrive. Whoever started the
   process starts another.
8. **Answers replay's pipe** ([Replay's pipe](#replays-pipe)), with the
   same code that answers a CALL.
9. **Runs a worker for `check`**, when it has workers
   ([A worker's own code](#a-workers-own-code-under-check)).

**Exit codes.** The server does not read one for its meaning: it logs it,
and starts another process whatever it is. The TypeScript adapter exits
with 1 when the socket closes, when it cannot start, and when it cannot
vouch for its own state, and with 0 after a run the server stopped. Under
replay and `check` the codes 0 and 2 have a meaning
([Replay's pipe](#replays-pipe)).

### An adapter with a hand-off of its own

An adapter may do the core's part itself. It is allowed, and unproved:
the transfer test and the thread checks are of the core, and say nothing
of another hand-off. `packages/vectors/transport_vectors.json` holds the
steps to test it against. It must do what the core does:

1. **Open its SHM region**: POSIX `shm_open` of the name given (`SHM`,
   `framework-{port}`, with no `/` in it; `shm_open` wants one before
   it; a worker process adds `-workers`) + `mmap`, twice, the request
   areas read-only from a read-only descriptor (SHM Region Layout).
   Read `slot_count` and `frame_max` from the region header.
2. **Poll the slots** under rule H: take each assignment as the
   steps above say, run the CALL from its own copy, write the RESULT
   and store `done = g` as the very last step. An assignment it does
   not run still gets `done`, with no answer.
3. **Take a run's turns, in a worker process**: `turn` and `reply` for
   its queries, and nothing in answer to a stopped run (`cancel = g`).
4. **Signal readiness**: connect to the control socket and send READY.
   Keep the socket open: the server treats its close as the sidecar
   dying.
5. **Exit when the control socket closes.** A sidecar that stays keeps
   polling the shared memory of a server that no longer exists.

### The vectors

An adapter is checked against the vectors the server writes
(`zig build vectors` writes them again; `ci -- scan` fails when a
committed one is stale), each read by the server's own code:

| File | What it holds |
|---|---|
| `frames.json` | Every CALL kind and answer kind, READY too, as hex and field by field (place, size, encoding, value), and the byte order of every field (`byte_order`) |
| `transport_vectors.json` | Rule H step by step, both regions: the server's words to store, the words and outcome a process must end each of its steps with |
| `param_vectors.json` | How each kind of value becomes a parameter; which cells are a boolean; what the server binds from each source of a one-trip prefetch; a list as one parameter and what `json_each` reads of it |
| `json_vectors.json` | JSON documents taken or refused in each field (a js or signals item, a dispatch's body, a worker's named data), and how a string is written in an item; and 512 documents the server's seeded PRNG made near its readers' edges, with its verdict on each in each field |
| `shm_layout.json`, `primitives.json` | The regions' layout and the rule's numbers; tags, flags and limits |
| `row_sets.bin` | Row sets as a CALL carries them, with every tag, empty sets and the names of columns |
| `random_vectors.json` | What `random` gives for a seed and a name, by each call |
| `registry_checksum.json` | A registry and the checksum READY carries of it |
| `method_vectors.json` | The methods and the byte of each |
| `route_match_vectors.json`, `route_table_vectors.json` | Which addresses a pattern takes and the parameters it finds; which action of a table a request is for |
| `query_param_vectors.json` | What a name of the address's query holds, percent signs decoded |
| `pack_name_vectors.json` | The name of a packed file: its size, its ending, whether anybody may fetch it |
| `worker_result_vectors.json` | What a worker's run becomes for its completion: its kind, data, class and place |

The adapter kit requires all of these but the two of the hand-off
(`transport_vectors.json`, `shm_layout.json`), which the core is tested
against.
