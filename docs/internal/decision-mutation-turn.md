# Decision: one mutation at a time (the mutation turn)

## What goes wrong without it

A handler computes its writes from the rows prefetched for it:
`transfer_inventory` reads both products, then writes
`inventory - quantity` and `inventory + quantity`. With several pipeline
slots, two such requests can both read the rows before either writes.
The second to commit then overwrites the first with values computed
from the old rows.

Measured on 2026-12-04 through the real sidecar, four slots: 2,000
concurrent transfers of 1 were all answered "Transferred" and the
target gained 500. One in four, exactly: one per slot.

This was reachable with several sidecars from the start, and with one
sidecar since a sidecar was allowed to serve every slot at once.
Zig handlers were never affected on their own: they read and write
inside one dispatch.

Since 2026-12-13 the example writes stock relative (`SET inventory =
inventory - ?2`), so its transfers would no longer overwrite each
other. The turn is still what makes a handler's decision hold: the
check it makes on its rows (enough stock) is about the rows its write
lands on (`decision-application-rules.md`).

## The rule

At most one mutation is between reading its rows and committing its
writes. `Server.mutation_turn` names the slot that is. Which one is next
is not a matter of who is ready first: every operation that may write is
given its time before anything of it runs, joins a queue in the order of
those times, and only the first in the queue takes the turn. So
mutations commit in the order of their times
(`decision-operation-time.md`). Reads take no turn and use every free
slot; a read that runs beside a mutation sees the rows either before or
after it, which is a valid order for two requests that overlapped.

This is TigerBeetle's prepare and commit, kept to the part of our
pipeline that needs it: the primary gives an operation its timestamp and
its place when it prepares it, several are prepared at once, and they
commit one at a time in that order.

**An action waits its turn, and is never run ahead and then run again on a
clash.** The owner does not want optimistic methods (2026-12-29: "I don't like
optimistic anything"). Deciding side by side and running again what clashed would
answer more saves a second where few clash, and least where most do; an action
could run several times before it counts. The way to more is several writes in
one trip ("Cost").

## The queue and the turn

`server_mutations.zig` holds both. `Server.mutation_queue` is the slots
of the mutations in flight, in the order of their times; a slot is in it
at most once, so it is bounded by the pipeline slots.

What a mutation needs before its first CALL decides how it starts:

| Path | Joins the queue | Takes the turn |
|---|---|---|
| Sidecar, two trips | when it takes its slot | after its first trip, before its declared queries run |
| An operation a worker submitted (named or failure) | when it takes its slot | the same |
| Sidecar, one trip | when it takes its slot: with the queue empty, or to wait there ("In a slot", below) | before its rows are read, which go with its first CALL |
| Zig handler | the same, before its prefetch; its `route` is given no time | the same |
| Cron that writes | when it starts, only with the queue empty | at once |

The first two run `route` and `prefetch` before they need a row, so
their first trips overlap with each other and with the mutation that has
the turn. One whose first trip is over and whose place is not the first,
or that finds the turn taken, waits in its slot
(`.execute_route_prefetch`).

The last three are **barriers**. Their rows are read before their first
CALL, so they have nothing to run until no mutation before them is left.
One that comes while others are in flight gives its slot back, having
run nothing, and waits: a connection in `mutation_waiting`, a cron as due
(`mutation_cron_waits`). While one waits, every mutation that comes after
it waits behind it; otherwise a steady load of two-trip writes would keep
the queue from ever emptying. Once a barrier has started, two-trip writes
start their first trips behind it.

**In a slot.** A barrier needs the turn to read its rows, not to be given
its time. So a request's barrier may join the queue behind others and
wait for the turn in a slot (`.mutation_wait`), and what comes after it
may start. It holds no sidecar's channel meanwhile: one is picked at its
turn, and if every sidecar has gone by then it waits for one as a request
that comes in then does. It takes a slot from the reads, so it does this
only where something is won by it (`Mutations.waiting_may_start`):

- a two-trip mutation is right behind it, whose first trip can then run
  beside those before it. Where clients send only one-trip writes, or
  those and reads, none waits in a slot;
- two slots are free, its own and that one's. So with eight slots at most
  four wait so.

A cron that writes does not: crons run one at a time and none more than
once a second, and what one holds up is short: the writes that come while
those before it end.

A one-trip mutation whose `route` reroutes it, or whose prefetch falls
back to two trips, is first already and keeps the turn over both.

A place is left in one function (`Mutations.leave`) however the
operation ends: committed, failed, timed out, its client gone, its
process dead. The next one is woken then. Nothing is given back but the
place: a time that was not used is a gap, and no order depends on there
being none.

**A request whose path names a read and a write.** Two routes can match
one address. The address decides which it is for
(`decision-annotation-routing.md`), and the server does not lean on the
sidecar having found the same. Such a request joins as a two-trip mutation if any of them writes
(`Mutations.request_kind`, from the route table, at no cost for a GET,
which no write may have). If it turns out to be the read, it leaves the
queue at its route result and reads at the time it was given. A route
result that names a write when no route of the request does is refused as
a violation: its phases ran at a read's time, with no place in the queue.

## Who goes next

`Mutations.resume_waiting`, run after every dispatch that finishes a
mutation and on every tick:

1. the first in the queue, if it waits for the turn and nobody has it;
2. an operation for a worker's end, if one is ready (`submitted_start`),
   the oldest dispatch's first;
3. a cron that is due (`cron_try_start`);
4. the connections in `mutation_waiting`, oldest first, as far as each
   may start.

A poll (`poll_sidecar`) tries the second and third, in the same order.
They come before the connections because they are otherwise looked for
only on a poll, and under load the queue may never be seen empty on one.

A submitted operation and the waiting connections take turns: after one
was started past them, the first of them is next
(`Server.mutation_waiting_owed`, `Workers.submitted_held`). A handle that
runs for a worker's end can dispatch the next worker, so such operations
can keep coming with no request behind them, and a one-trip write with no
two-trip one behind it starts only when the queue is empty. For a day the
rule here was that submitted operations always go first; four chains of
workers then kept three one-trip clients from being answered at all, with
two slots and with four.

**What one waits for.** A mutation waits for those before it, each of
which ends within the sidecar's response timeout. A slow or silent first
trip therefore holds up every write behind it for up to that timeout,
also those of another request process. That is the price of the order.
It was so before for a mutation that was slow with the turn; what is new
is that a first trip counts too.

**Reads and waiting writes take turns for a slot.** Mutations that wait
are asked first when a slot is let go, and a request that waits for a
slot is asked after them, the reads among these. Enough clients of
two-trip writes would then take every slot there is. So after a two-trip
write was started past such requests, one slot is left for them until one
of them got it (`Server.suspended_owed`). A live page's re-render that
found no slot is left the next one too (`Server.stream_owed`).

What sets the shares is not that turn alone. A one-trip write that waits
in a slot is started together with the two-trip one behind it, so the
pair needs two slots, and a slot let go on its own goes to a read. "What
was tried" has the version that keeps it for the pair.

This is not only a matter of speed. In the first version of the queue
(76056e97, never released) one one-trip write was enough to form the line
of waiting writes, 14 clients of two-trip writes kept it from emptying,
and three clients that read were not answered at all: 338 answers to the
others, and the test gave up. An open live page was not rendered again
under the same writes either. "None starves" and "a live page is rendered
again" in `sim_sidecar_slots.zig` are those tests.

## What was tried

- **The turn taken after the first trip, by whoever was ready first**
  (until 2026-12-25). Fast, and its times were not in the order of the
  commits: the time was taken before the first CALL, so a later one could
  commit first.
- **The turn held over both trips**, taken together with the time
  (built 2026-12-25, never released). Right, and no first trips
  overlapped: `create_order` at 64 connections went from 60k to 38k a
  second.
- **Asking a prefetch again under the turn** when another mutation has
  committed since. One more trip under contention, and one operation
  would see two times.
- **Letting the SDK say whether `now` was read**, and moving the time
  when it was not. It makes the order depend on every SDK telling the
  truth about its handlers.
- **Every barrier waits on its connection until the queue is empty** (the
  queue's first version, 76056e97, never released). Clients that
  alternate one-trip and two-trip writes lost 3%. "Cost" has the cause.
- **One free slot always left for the reads**, in place of taking turns.
  With one-trip writes, two-trip writes and reads side by side, 64
  connections, it moved 6.8k writes a second to the reads (7.8k of each
  kind of write, not 11.2k), and was no faster in all.
- **Slots in the order the requests came** (2026-12-26). Each connection
  got a number when its request came in, and a slot was left for the
  requests that wait for one only when the first of them had come before
  the first waiting write. That alone changed no rate. With the one free
  slot also kept for a one-trip write and the two-trip one behind it when
  they had come first, writes got what they had before the queue, and the
  reads and the total less than that ("Cost").

## Cost

64 connections, real sidecar, req/s, before → after:

| | before (wrong answers) | after |
|---|---|---|
| `transfer_inventory` (two writes) | 41k | 30k |
| `create_product`, already exists | 72k | 52k |
| `get_product` | 68k | 70k |
| 32 readers beside 32 writers | — | 43k reads, 23k transfers |

The queue against the version before it (d4300ae1, where a two-trip
mutation took the turn after its first trip, whoever was ready first),
measured 2026-12-25 on the owner's machine: real sidecar, server and
sidecar on a core each, the database in memory, the two versions run in
turn, eight runs or more each. Requests a second, the mean and in
brackets the lowest and highest:

| 64 connections | before | with the queue |
|---|---|---|
| `create_order` refused (two trips) | 57.3k (48.1-60.2) | 57.3k (47.2-60.5) |
| `create_order` committed, without its worker | 14.2k (12.9-14.7) | 14.1k (12.3-14.7) |
| `transfer_inventory` (one trip) | 29.1k (27.2-29.7) | 29.1k (26.2-30.2) |
| those two alternating on each connection, the order refused | 38.3k (37.1-39.6) | 38.5k (37.2-39.8) |
| those two alternating, the order committed | 18.9k (18.4-21.2) | 20.0k (18.4-21.2) |
| 32 readers beside 32 two-trip writers, refused | 79.1k (78.4-79.5) | 80.0k (78.7-80.7) |
| the same, committed | 26.7k (26.2-27.5) | 26.6k (25.2-27.9) |
| 32 readers beside 32 one-trip writers | 72.1k (70.6-73.2) | 73.0k (71.7-74.5) |

With one connection the means differ by 0.6% to 1.3%, either way; with
two (a reader and a two-trip writer) and three (and a one-trip writer)
the queue is 0.3% and 1.0% ahead. An earlier measurement had the refused
order 1.7% lower with the queue. Twenty runs of each at 64 connections
say no: 0.1% apart.

Against main as it is on 2026-12-26 (ae01978b), which this is merged
with, ten runs of each version, the two taking turns; the shop's orders
read one row more there than in the tables above:

| 64 connections, req/s | main | with the queue |
|---|---|---|
| two trips, the order refused | 45.9k (45.2 to 46.2) | 46.4k (45.7 to 46.6) |
| one trip | 30.9k (30.7 to 31.2) | 31.0k (30.7 to 31.2) |
| those two alternating | 35.3k (35.0 to 35.6) | 35.4k (35.1 to 35.7) |
| the same, the order committed | 17.8k (17.6 to 18.0) | 18.2k (17.4 to 20.3) |
| three fifths reads, a fifth of each write | 68.9k (67.8 to 69.6) | 74.1k (71.8 to 75.0) |
| one connection, the two alternating | 24.5k (24.4 to 24.6) | 24.3k (24.2 to 24.4) |

Before that the refused order alone was 1.4% lower, over 90 runs of each.
Half of that order's extra work was one thing, since removed. The
sidecar does the same work for a request as before. The server ran 8%
more instructions, but 7 of the 8 were its event loop looking more often
for something to do; the work itself was 1% more, 102,900 instructions
for 101,900. A mutation asks about its place in the queue some eight
times, and each question searched the queue, or moved its end with a
call to copy memory. Which slots are in it is now kept as bits
(`MutationQueueType.members`), and a request takes 450 instructions
less. The other half is in no one part of the queue: with its time, its
assertions or the checks as it is left taken out, one at a time, the
count fell by 30 or less, and with a step of the resume taken out it
rose by 350, for the compiler had inlined other calls: what is left is
no larger than that. Such work counts for more than its size, because one
mutation has the turn at a time: what the server does between one's
answer and the next one's CALL holds up every one that waits.

**Where the version before was faster for one kind of write, it was so by
not answering the other.** Clients that each send one kind only, 64 in
all; the same runs:

| | before | with the queue |
|---|---|---|
| half two-trip writes, half one-trip | 58.9k and 0 | 19.3k and 19.3k |
| a third each: two-trip, one-trip, reads | 33.0k, 3.3k, 38.4k: 74.8k in all | 11.1k, 11.1k, 54.5k: 76.7k in all |
| three fifths reads, a fifth of each write | 13.9k, 12.1k, 45.9k: 71.9k in all | 11.7k, 10.8k, 53.4k: 75.9k in all |

A mutation that waited in its slot was given the turn before one that
waited on its connection. As long as other clients kept sending two-trip
writes, one was always in a slot, and one-trip writes were not answered
at all: none in five seconds. A queue in the order of the times cannot do
that. In the last row both kinds of write are slower and the reads
faster: reads and two-trip writes waited for a slot in one line, and now
more of the slots go to the line the reads are in ("Who goes next").

**Ruled by the owner on 2026-12-26: the split stays as it is, and no slot
is kept for the pair.** What was decided on, three fifths of the clients
reading and a fifth sending each kind of write (four runs of each,
alternating, requests a second):

| | two-trip writes | one-trip writes | reads | in all |
|---|---|---|---|---|
| before the queue (d4300ae1) | 15.1k | 13.1k | 49.7k | 78.0k |
| with the queue, as it is | 12.6k | 11.6k | 57.6k | 81.8k |
| a slot kept for the pair, not built | 14.5k | 13.4k | 46.7k | 74.6k |

With a third of the clients each, a slot kept for the pair costs more:
67.5k in all, where the queue as it is has 82.7k and the version before
it had 81.3k.

A pair of writes costs the sidecar about seven times what a read does,
so each one more is seven reads fewer. None of the three does less work;
they divide it.

The same shows in how long one waits where the rates are equal. Of
clients that alternate, 99 of 100 two-trip writes were answered within
0.2 ms before and one-trip ones within 8.7 ms; now it is 4.3 ms for both.

**Why alternating writes lost 3% in the queue's first version.** Counted
in the server at every step, 64 connections, the order refused:

| | before | first version | now |
|---|---|---|---|
| a two-trip write is held behind a barrier while a slot is free | 0% of the time | 85-92% | 63-66% |
| one CALL is out at the sidecar, no more | 52-54% | 61-68% | 52-56% |
| none is out | 0% | 0% | 0% |

The server's core was 72-78% busy in all three. So the sidecar was never
seen idle, but more often it had only one CALL, and nothing to take up
when it was done with it: the first trips that could have been waiting
there were held behind a barrier that had nothing to run either. Now it
waits in a slot with its place taken, and the first trips behind it are
out. Plain work for each request is not a part of it: before and now,
server and sidecar spend the same instructions a request, within the
differences between runs.

A mutation costs one sidecar round trip with nothing else writing,
about 33 µs. Batching several mutations into one round trip is the way
to get that back, and is not done.

## Tests

`sim_sidecar_concurrency.zig` (a submitted operation's in
`sim_sidecar_workers.zig`, a cron's in `sim_sidecar_cron.zig`),
"mutation turn: ...": first trips of two mutations are out at once; they
come back in reverse and commit in order; the first fails, times out,
loses its client or turns out to be a read, and the second goes on; a
barrier is not starved by two-trip writes that keep coming, a one-trip
one, a Zig handler and a cron; clients that send only one-trip writes
beside clients that send only two-trip ones are each answered within
three answers to each of the others (in the version before, not at all);
a read does not wait; a closing sidecar
answers the one in flight and those waiting.
`sim_sidecar_mutation_time.zig` has the times.

Those have two slots, where a barrier never waits in one.
`sim_sidecar_slots.zig`, "mutation slot: ...", has four, as a project's
server has: a one-trip write, on the sidecar and in Zig, waits in a slot
and the first trip behind it runs beside; it does not take the last free
slot; its client leaves, its sidecar goes or its deadline passes, and
the one behind goes on; with no sidecar ready at its turn, those behind
go on and it runs later at a new time; reads and both kinds of write in six mixtures,
none starves, by the same bound of three answers; a live page is
rendered again; with one-trip writes and reads only, none waits in a
slot; a cron and a submitted operation go in while the queue never
empties. With two slots and with four (`sim_sidecar_workers.zig`), chains
of workers whose operations keep coming do not starve a one-trip write,
by the bound of three answers again. The fuzzers of the sidecar have four
slots too.

## How it is held

`src/mutation_turn_fuzz.zig` (fuzzer `mutation_turn`) keeps up to
seven clients sending read-modify-write transfers between accounts, on
one trip, two trips and the Zig handler, beside reads, while the
simulated sidecar answers in random order after random delays, from
the rows its CALL carried. Writes and handles fail, sidecars go silent
or restart, and clients leave, at swarm ratios. The order of commits
is the log's: the server writes an entry in the transaction just
before its COMMIT, one at a time, and recovery replays that order. The
fuzzer reads each entry as it is written, replays it into a serial
model, asserts the entry's writes are the ones the model computes from
the state before it, and compares the database with the model. A
request told it applied committed exactly once; one told nothing
changed never did; the sum of the accounts never changes; a read shows
some state the model passed through while it was in flight. The clock
steps back and ahead meanwhile, and each commit's time is after the
last's (`decision-operation-time.md`). It counts the steps in which two
first trips were out at once (`first_trips_overlap`): a server that ran
them one at a time would pass every other check.

Bugs planted to see that it is held (2026-12-25), each caught by a
simulation test, by the fuzzer, or by both: the turn granted in the order
the first trips come back, with the server's assertions and with them
silenced; a place kept after its operation ended; a barrier started
beside others; a time issued after the last committed one, or the same
one twice; nothing waiting behind a barrier, a connection's or a cron's;
a read that keeps its place; first trips sent one at a time; the second
CALL at another time; a restart that forgets the log's last time.

For the wait in a slot and the turns taken, seventeen more, each caught
by a simulation test, eight by the fuzzer too: rows read without the turn; never in a slot, or
always; the last free slot taken; no slot owed to the reads, or the debt
forgotten by a try that got none; none left to a re-render; a submitted
operation held behind a barrier; the one that waits not woken; its
deadline passed over; another time at its turn; a sidecar taken for
granted at its turn; a place before one that came earlier; a cron that
does not hold others back; submitted operations that never take turns
with requests; with no sidecar at its turn, its place kept, or its time.
The fuzzer asserts, on a run long enough and
with both kinds of write, that some waited in a slot (`slot_waits`).
