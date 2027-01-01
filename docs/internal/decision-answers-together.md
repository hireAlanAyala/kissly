# Decision: answers that are ready together leave together

## What goes wrong without it

An answer used to be sent by a call of its own (`sendto`) the moment it
was written. A look that found six answers entered Linux six times, and
each entry cost more than the page's own code beside it
(`network-cost.md`: 27 µs of Linux to 17 µs of ours for a small page).

## The rule

An answer's bytes are never sent within the call that wrote them. The
connection queues one send on the ring (`Connection.send_queue`), and
how it ended is told by that send's completion and by nothing else. The
server gives Linux what it queued before it hands control back
(`IO.submit_queued`): the answers one look found leave in one entry.

It is the path the server always had for a socket that would not take
an answer at once, and the only path on macOS (kqueue's `send_now`
always says no). Now it is the only path anywhere, so its rules are the
only rules.

**Who owns a queued send.** The connection, from `set_response` to the
completion's callback: it is `.sending` (a stream: `.streaming` or
`.ending`) with `send_completion.operation == .send` the whole time,
which `invariants` asserts. The slot that made the answer was let go
before. The buffer, the connection's own or a borrowed large one, is
not written and not given back until the completion is back
(`send_complete` and `close` assert that no send is with the kernel).
The connection is not closed, freed or used again meanwhile, so the
socket a queued entry names cannot have become another client's. To end
one early its socket is shut down, and the send comes back failed.

**What may happen meanwhile**

| Who | What it does with a send in flight |
|---|---|
| The slow-client rule (`connection_bounds.zig`) | As before: it watches what the client acknowledged, and shuts down one that takes too little; the send fails and its callback closes |
| The request's deadline, a CALL's time limit | Both end before an answer is written. A send has no limit of the server's but the slow-client rule and Linux's own |
| The idle and arrival limits | Count from the completion |
| The client goes | The send fails, or the receive after it does; the callback closes |
| The server stops | A stop that waits counts a connection with a send out and lets it finish. What becomes of the connection after it was decided when the answer's header was written (`Connection.after_decide`), and is not asked again: an answer that said keep-alive before the stop began keeps its connection, which is read for the stop's grace from that answer's end (`decision-stop.md`). One that does not wait exits after a tick or a look, each of which has submitted: the last failure page is Linux's when the process ends |
| The handlers' process is lost | Its slots are failed and their clients answered: more queued sends. An answer already out belongs to its connection, not to the process |
| The next request on the connection | Read in the completion's callback, never inside the dispatch that answered: `dispatch_request` asserts it is not entered twice |

**Which sends**

| Send | Ring first? | Why |
|---|---|---|
| A page, a save's answer, a failure page, a refusal the server writes as a page | Yes | They are what a look finds |
| A large answer | Yes | The same call. Its buffer is held to the completion, so the answers of one look can hold every large buffer though each client reads at once: the look then leaves the next answer unread until the IO has run (below) |
| An answer one send does not finish | The first send. After a partial completion: what the socket takes at once, then the ring | The first is the one that travels with others; the rest is the code that was there |
| A stream's opening answer, events, heartbeats, its terminating chunk, its refusal with `retry` | Yes | Found in a look or made in a tick, up to 64 at once. A stream has one way too |
| A file, a packed file (`connection_files.zig`) | No | Headers then body within the pass that read the request: the ring would add a trip and save no call. Not measured |
| The refusal of a request over a limit, a development upload's answer | No | A connection that is ending, with a bounded machine of its own. Rare |

**When the ring is submitted.** `Server.tick`, `Server.poll` and the
processes' start-up tick end with `IO.submit_queued`; a wait
(`IO.run_once_for_ns`) ends with it, and `IO.run` already submitted what
its callbacks queued. So every place an answer is made is followed by an
entry before the loop does anything else, and a lone answer leaves at
once: it waits for no later answer, no tick and no timeout. Nothing is
entered when nothing is queued. The simulated IO asserts it: an
operation queued and not submitted before the IO runs again stops the
test (`SimIO.submit_owed`).

**A full submission queue.** The ring has 256 entries and every entry
into Linux empties it. An operation that finds it full waits in a list
of the ring's, and `submit_queued` goes round until that list is empty.
What bounds it: an operation is a completion some owner holds, so no
more can wait than exist. Nothing is dropped, nothing allocated.

**macOS.** `submit_queued` is nothing on kqueue: its operations are
tried in the next `run`, as they were. Nothing else changes there.

## Decided at the write, not at the completion

Between an answer's write and its completion other things now happen:
the rest of the look, a tick, a stop asked. Two things were read at
both ends, and both were found by attack (2026-12-31).

- **Keep-alive or close.** It was asked when the header was written
  and again when the send ended, and a stop begun in between closed a
  connection whose client had just been told keep-alive: its next
  request, already written, was read by nobody (with 64 full
  connections, 17 stops of 20 lost one or more; before, none). It is
  asked once now, by whoever writes the `Connection` header, files
  included (`Connection.after_decide`), and the completion only reads
  what was decided. Such a connection is then one of the stop's kept
  connections, read for 100 ms from its own last answer.
- **Whether a large buffer is free.** A send that ended in its call
  gave its buffer back before the next answer was read. Held to the
  completion, the buffers of one look, or of a look and the tick after
  it, are all out when the next large page is read, and it was refused
  though every client read at once (16 of 145,215 pages of 129 KB with
  8 in flight; before, none). What bounds how many are held is the
  slots that hold one (each within one dispatch) plus the sends out.
  Three ways to have enough: a buffer for every connection (128 of
  128 KiB, 16 MiB more on a server of 52 MB: what
  `decision-send-buffer-size.md` chose not to pay); more buffers (no
  count is enough, since a look follows a look); or the answer waits.
  It waits: when no buffer is free and one is with a send the IO has
  not run on, the look reads no further answer until the IO has run
  (`ResponsePool.returns_soon`, `Server.Answers.take`), and the answer
  that waited is read first. One pass of the IO at most, and at once:
  a send to a client that reads is done in the entry that submits it,
  so its completion runs in the pass that follows, and a buffer is
  waited for only from its send queued until the IO has run once
  (`IO.passes`). The answer left unread is a slot in flight, so the
  loop does not sleep before that pass. After it the send is over, or
  its reader is slow and nobody waits for it again: with every buffer
  so held a large page is refused, as before. No memory.

  The bound was two ticks at first, and that was a fault of its own:
  a send that never completes (a client that reads nothing, its socket
  full) was waited for by every answer, a save's with the mutation
  turn among them, and one visitor with eight connections that asked a
  large page on each in turn kept the whole server waiting with them.
  A time is the wrong bound. What a wait rests on is that the kernel
  had the send and the completions ran once; that is counted, and a
  send that never completes now ends one look early, once.

A third thing the attack found is older than this change and weighs
more with it, since an answer now waits behind a submission where it
used to leave by a call of its own: Linux refusing a submission for now
(EAGAIN, EBUSY). TigerBeetle's answer, ours by copy, is to wait for one
completion, and none comes when every client waits for an answer that
is in the refused submission. The server now takes what completions
there are and tries again, after 1 ms when there were none, for 5 s at
most (`flush_submissions` in `io/linux.zig`).

## What it costs

- A request written behind another on one connection is read when the
  answer before it is sent, one entry later, where it used to be found
  inside the same pass. Browsers do not write requests that way.
- An answer that leaves alone gains nothing, and costs the server's
  thread about 3 µs more than the call did: its completion is one more
  thing to take from the ring. Measured: 66% to 69% of its processor at
  10,000 requests a second on 64 connections, 39% to 41% for one
  connection in turn. One connection in turn was no slower (6,287 and
  6,345 a second). Held at 10,000 a second the slowest 1% of saves had
  a higher median, 1.7 ms [1.4 to 2.3] before and 2.2 ms [1.5 to 2.4]
  after, over 8 and 11 rounds: the ranges overlap, so a small real
  delay is neither shown nor ruled out.

## What was measured

2026-12-31, on a rented virtual machine with two processors (AMD, Linux
6.8, Dallas), the load from a second machine beside it, the example
shop's first page (3.6 KB, one query) and its save. Before and after in
turn, five rounds of 8 s each; the median, and the range in brackets.
In every round the saves the clients were told of are the rows moved,
and no answer was wrong.

| Load | Before | After | |
|---|---|---|---|
| Pages, 64 connections | 21,538 a second [21,499 to 22,033] | 26,287 [25,860 to 26,531] | +22% |
| slowest 1% of them | 10.3 ms | 9.5 ms | |
| Saves, 64 connections | 14,175 [13,275 to 14,443] | 15,851 [15,570 to 15,916] | +12% |
| slowest 1% of them | 8.9 ms [8.1 to 10.2] | 7.7 ms [7.2 to 9.0] | |
| Nine pages to a save, 64 connections | 18,720 and 2,079 | 21,948 and 2,439 | +17% |
| slowest 1% of the saves | 9.3 ms [8.4 to 10.0] | 8.6 ms [8.1 to 9.0] | |
| One connection, each page in turn | 6,287, 0.15 ms each | 6,345, 0.15 ms | the same |
| 500 a second on 16 connections | 0.29 ms, slowest 1% 0.9 ms | 0.28 ms, 0.6 ms | the same |
| The mix beside 32 live pages open | 18,082 and 2,009 | 21,615 and 2,401 | +20% |
| events the live pages got | 84 | 84 | the same |
| Pages beside 8 readers that take 1 KB each 10 ms | 22,051; the readers 1,512 answers | 26,547; 1,512 | +20%; the same |

Interrupts fell from 56,400 to 39,800 a second under pages. Memory is
the same (47.5 MB). In every full load both processors are full before
and after (the server's thread 95%, Node 98%): the gain is less of
Linux's work for each page on the server's.

## What ships

The table above is this change alone, with 4 requests in flight. The
server ships with 8 (`build_project.pipeline_slots_default`, changed
beside this; `decision-runtime-topology.md`). The same rounds, the
same machine, both changes against neither:

| Load | Neither | Both |
|---|---|---|
| Pages, 64 connections | 21,538 a second | 28,221 [27,949 to 28,519], slowest 1% 8.6 ms |
| Saves, 64 connections | 14,175, slowest 1% 8.9 ms | 15,410 [14,836 to 15,873], slowest 1% 8.3 ms |
| Nine pages to a save | 18,720 and 2,079 | 23,747 and 2,639, the saves' slowest 1% 8.6 ms |
| Memory | 47.5 MB | 52.3 MB |

## What was not chosen

- **The same calls, made at the end of the look.** Measured as a build
  that was not kept: pages +18%
  (25,381), the mix +14%, saves +9%: most of the gain, not all. It also needs a state the ring does
  not: an answer written with nothing started.
- **Leaving the submission to the next entry**, as the prototype did.
  The next entry is usually at once, but a tick's work can come first,
  and a server that stops would exit with an answer still queued.

## Not tested

- Real hardware, and https: every number is from one kind of rented
  virtual machine, over plain connections on a private network.
- More than 64 connections, and pages larger than a socket's buffer
  under load (a large answer's path is tested, not measured).
- macOS: compiled, not run; its path did not change.
- A server that stops with a send queued is tested at the connection
  (`sim_connection_answers.zig`), not as a killed process with a real
  client.
