# Decision: a stop answers what the server holds, and promises nothing

2026-12-28. Until now the server had no stop of its own: at SIGTERM it
killed the processes it had started and died. That was safe, and still
is: what was answered as saved is on the disk, and the next start reads
the log. But every update is a stop, and a request that was being
answered in that moment was cut off: its save was made or not, and the
person who sent it was told nothing. An update is the one stop that
happens on purpose, in the middle of the day, on every site.

Now, at SIGTERM, the server first answers the requests it holds, for at
most five seconds, and then stops exactly as before
(`dte/stop_wait.zig`, `stop_check` in `main.zig`).

## The rule: a stop may give answers, never safety

Nothing about what is saved may rest on the stop having run. So the wait

- writes nothing that a crash would not, syncs nothing, checkpoints
  nothing, tidies nothing;
- leaves no mark of a clean end, and no start looks for one: there is
  one start, and it reads the log as after a crash, every time;
- waits for no worker, and starts none;
- is not extended by anything: five seconds, and a second signal ends it
  at once;
- does not run when the database's files are in trouble: they are
  checked first, and the rescue goes before any answer.

A kill at any moment of the wait is an ordinary crash. The crash tests
stay on `kill -9`, and the simulation kills the server at every tick of
the wait and restarts it as after any crash.

Why hold to this, when a clean end could save the next start some work:
a server with two ends has two starts to test, and the one that runs
after a power cut is the one that runs least. TigerBeetle has no stop at
all for that reason. We keep its reason and add only what a crash cannot
give: the answer to a person who is waiting.

## What the server holds, and what each gets

From the tick in which the stop is read:

| What | It gets |
|---|---|
| A caller the kernel holds for the port (connected, not yet accepted) | Taken, in that same tick, and then it is one of the rows below |
| A caller who comes after | Refused at once by the kernel: the port is closed to new callers. The proxy tries it again until the next server has the port (below) |
| A connection with no byte of a request (a browser's or proxy's kept connection) | Read for 100 ms more, and a request that comes on it is answered. Then let go, as one idle for its time is (below) |
| Every answer written during the wait | Says that its connection ends (`Connection: close`), and ends it |
| An answer written before the stop, still being sent when it begins | What its header said: one that said keep-alive keeps its connection, which is then the row above it, with its 100 ms from the answer's end |
| A request half received (a slow sender, a large body, an upload to a development server) | Received on, within the bounds every receive has, and answered if it is whole in time. Closing it would leave its sender with an error for a request that never ran |
| A request waiting for a slot, or for the mutation turn | Its turn, and its answer |
| A request whose handler is running | Its answer: its page, or the failure page when the handler does not return in the 5 s every CALL is given |
| A page being sent to a slow reader | The rest of it, within the bounds every send has |
| A live page (a stream) | Ended at once, as one that lived its ten minutes is: the browser opens it again, and reaches the next server. A re-render in progress is dropped: it has no one to answer |
| A worker's run in progress | Nothing: it is cut off when the server stops, ends `no_answer` at the next start, and its failure action runs. As at any stop before this one |
| A worker a request dispatched during the wait | Not started. The dispatch is in the log; the next start ends it `no_answer`, as it does after a crash |
| An operation a worker's run named, the run having ended during the wait | Not started. The run's end is recorded as any is, and the next start runs the operation |
| A cron that is due | Not started. It runs on the next server |

The server stops when no connection is left, which under ordinary load
is a few ticks, or when the five seconds are over. What it still holds
then gets no answer, as at a kill, and the log says how many
connections that was.

### The departure: a part of a request is held

The first statement of this stop was "finish only requests whose bytes
have all arrived". We hold a part of a request too, for two reasons.
Closing a connection that has sent half a request gives its sender a
broken connection, and through a proxy a 502 for a save: the worst
answer, for a request that could have been served in the next
millisecond. And the rule it would protect is kept anyway: the wait has
one limit, and a sender that is slow on purpose holds the stop for five
seconds and no longer.

### Not only in production

`dev` stops its server at every rebuild, with SIGTERM. The wait is the
same there: a developer's request in progress is answered and then the
server is replaced. No option turns the wait off, and none changes its
length: a second signal is the way to end it.

## The limit: five seconds

`stop_wait_max_ms`, 5,000, with its reasoning beside it. It is the time
a handler's CALL is given, so every request whose handler was running
at the stop is answered within it, by its handler or by the failure
page. A request that was still waiting for its turn behind a handler
that hangs can pass the limit, and gets no answer.

With the next start (a second or two) the whole update stays under the
10 seconds the guide's proxy holds a visitor for (`lb_try_duration`).

## A second signal, and SIGINT

A second SIGTERM, or a SIGINT, during the wait ends it at once: the
stop as it always was. SIGINT (Ctrl-C) never waits: someone at a
terminal who presses it wants the prompt. SIGKILL is a crash, as ever.

A stop asked while the server starts (while it waits for its handlers,
or applies a migration) is immediate too: it holds no request yet. In
the wait for the handlers nothing was changed, so the stop keeps what
you built: the tables are as the version before left them
(`decision-start-order.md`). During a migration the signal kills the
server, and the migration's transaction is rolled back by SQLite.

## An update: the port is handed over by closing it

An update stops one server and starts the next on the same port. There
is no moment at which both have it: the next server cannot start before
the first has let go of the database.

So the callers must be made to wait somewhere, and the only one who can
hold them across two processes is the proxy. It does so when the port
**refuses**: a connection that is refused has sent nothing, and the
guide's Caddy tries it again for 10 seconds. A caller the kernel had
*accepted* for a server that then ends is different: it has sent its
request, it gets a reset, and a proxy does not send a save twice.

Hence the order at the stop: the callers the kernel already holds are
taken (they are answered), and then the port is closed to new ones
(`shutdown` on the listening socket) in the same tick, five seconds
before the process ends. From then on a caller is refused in
microseconds and held by the proxy, and reaches the next server.

### The connections a proxy keeps

A proxy keeps connections to the server open and sends each next
request on one of them. HTTP/1.1 gives a server no way to say that such
a connection is about to end: the server can only close it, and a proxy
that was sending its next request in that moment has sent a request
nobody reads. It answers 502, and does not send a save twice.

The first build of this stop let every such connection go in the tick
after the signal. Measured with the guide's Caddy, 20 people saving
through six updates, that lost between 0 and 9 saves a run (20 in 54
updates), each a 502, Caddy's log saying "server closed idle
connection". So two things were added:

- **Every answer during the wait ends its connection** and says so. A
  proxy obeys that: it calls again for its next request, is refused,
  and holds it for the next server.
- **A kept connection is read for 100 ms more** (`stop_idle_grace_ms`,
  with its reasoning beside it). A request that comes in that time is
  answered, with the same ending. Only a connection that saw no request
  in ten ticks is let go idle, and its end is told to the client in
  that same tick, not a tick later. The ten ticks are also each
  connection's own, from its last answer: a client told keep-alive just
  before the stop may write its next request the moment it has that
  answer, however late a slow reader took it. Keep-alive or close is
  decided once, when an answer's header is written
  (`Connection.after_decide`): the stop changes it for the answers
  written after it, never for one already told.

The cost is that a stop takes 100 ms when a browser or proxy keeps a
connection open with nothing to say, which is nearly always. With the
proxy under load it takes less: every connection gets a request, is
answered and ends.

### What is left of the fault

A caller whose connection the kernel completes between the last accept
and the closing of the port, a few microseconds. It is reset, and its
request never began. And a request a proxy writes on a connection that
was quiet for the whole grace, in the instant it is let go: the same
race every idle timeout has. Neither can save anything without its
answer: a request the server never read ran nothing.

Without a proxy, a browser that calls in the gap gets "connection
refused". The guide's setup has the proxy; this is one more reason.

## What systemd and Docker must be told

Both send SIGTERM and then kill after a time of their own. That time
must be longer than five seconds, or the wait is cut.

- **systemd.** The guide's unit has `KillMode=mixed` (the signal goes to
  the server alone, which ends its own processes) and
  `TimeoutStopSec=infinity`, which it needs for another reason: a server
  whose database was deleted under it holds the only copy and must not
  be killed while it writes it out. Nothing to change. systemd's default
  is 90 seconds, also enough.
- **Docker.** The template's Dockerfile said `STOPSIGNAL SIGKILL`,
  because a stop had nothing to do. It now says nothing, so `docker
  stop` sends SIGTERM and waits its 10 seconds: twice the wait. A
  shorter `--time` than 6 cuts answers short and harms nothing else.
- **Kubernetes** and the like: 30 seconds by default. Enough.

## What a person sees when no answer came

At the limit, or at a kill, a request can still be left without an
answer. The page's script then says: "No answer came. It is not known
whether this was saved. Look before you do it again."

## Measured

The guide's setup on one machine: Caddy with `lb_try_duration 10s` in
front of a deployed server, 20 people each saving an item, waiting 20
ms and saving the next, and six updates a run (SIGTERM, the end waited
for, the next server started on the port and data). Every save was then
looked up in the table. 2026-12-28, on a machine that other work was
using.

| | Updates | Saves | Not answered (502) | An update | Saved and not answered |
|---|---|---|---|---|---|
| Before: SIGTERM ends the server at once | 12 | 18,967 | 217 | 18 | 0 |
| The stop, kept connections let go at once | 54 | 68,110 | 20 | 0.4 | 0 |
| The stop as built (the grace, answers that end their connection) | 72 | 111,393 | 0 | 0 | 0 |

Before, every person with a save in progress at the stop got a 502.
None of those saves was in the table: the server commits and answers in
one tick, so in this measurement a cut save was one that had not run.
A person cannot know that, and the page says so.

The longest a person waited for an answer: 0.9 to 2.6 seconds in a
run, before and after alike. It is the next server's start, most of it
the handlers loading. The stop itself took 30 to 140 ms of it (20 to 30
before). In one
update of the 72 it was 8.4 seconds, and in two others over a second:
the one that was looked at had the server notice the signal 1.36
seconds after it was sent, its loop held in a write while the disk was
busy with other work, and then stop in 22 ms. Everyone was still
answered, inside the proxy's 10 seconds.

## Checked

- `dte/stop_wait.zig`: the machine's own tests (the limit, a
  second signal, the tick counter's wrap).
- `sim_sidecar_stop.zig`: the stop asked at every tick of a save; the
  server killed at every tick of the wait and restarted; a handler that
  never answers; a connection with no request, and a request that comes
  on it within its grace; a part of a request; a live page; a cron that
  is due; a worker dispatched during the wait; an operation a run named
  during it.
- `mutation_turn_fuzz.zig`: every run ends with a stop asked under load
  and faults. No caller is taken, no cron starts, the commits go on
  matching the model, and a request left unanswered when the server
  stops with no connection committed nothing.
- `project_tests_stop.zig`, real processes: three updates under eight
  people saving without pause, each save then looked up in the table: it
  is answered and there, or not answered and not there, and at most two
  the server had taken are cut (the gap at the port, above). The limit
  with a handler that hangs, the port refusing during the wait, a second
  signal, SIGINT.

Each rule was broken once to see its test fail; the list is in the
report of the change.

## Not done

- **The words when no answer came** do not say to look before doing it
  again. They are the page's script's, and changing them changes the
  script every project builds.
- **A caller between the last accept and the port's closing** is reset.
  Closing that gap needs the port to outlive the process (the service
  manager holding it, or the next server taking it over), which is a
  design of its own.
- **A request behind a hung handler** can wait past the limit and get no
  answer.
