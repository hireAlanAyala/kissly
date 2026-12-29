# Decision: a server that was just started holds its first visitors

2026-12-28. The code: `src/framework/first_start.zig`, carried out by
`first_start_check` in `src/main.zig`.

## What was wrong

The server listened as soon as its port was its own, and its handlers'
process was ready a second later. Every request in between got the failure
page: at each deploy, and at the first page of whoever tried a site for the
first time.

## What was decided

- **The server binds and listens at once, and accepts no connection until
  the first process that answers requests is ready, and the migrations
  are applied after that.** A port that is taken
  still ends the start at once, before the log and the tables are touched.
  The kernel holds the callers, and each gets its page.
- **Only at the first start.** When every process is gone later, a request
  gets the failure page at once, as before
  ([the fault model](decision-sidecar-fault-model.md), "no queuing"). The
  server itself holds no request in either case.
- **Migrations are not counted**: they are applied after the wait ends,
  once a process is ready, and before the first caller is accepted
  ([the order of a start](decision-start-order.md)): a start that ends
  here has changed no table.
- **The wait is 30 s at most** (`first_start_max_ms`, with its reasoning).
  Past it the server stops with a non-zero exit, and the last it says is
  the handlers' own error. Until then a start that fails is tried again, at
  the supervisor's waits. Its reason is said in full at the first failure,
  and again only when it is another one (`Supervisor.failure_keep`): the
  last words then name it in one line. At first it was kept until the 30 s
  had passed, and whoever looked at the log after a deploy saw a site that
  hung and no reason. A process that runs and neither fails nor is ready
  is said after 5 s (`first_start_said_ms`). It is a limit and not a
  choice: there is no option.
- **`--development` does not stop.** It accepts as soon as a process is
  ready or has failed, or after 10 s, so that the page says what is wrong
  while the developer saves a fix.
- **A server whose routes are all Zig waits for nothing**, and neither does
  one that was given no command: its sidecar is somebody else's to start.

## The port's line on stdout comes first, not last

The first plan was to write the port, which `dev` and every test wait for,
only when the server accepts. That breaks it: a handler file that prints as
it loads writes to the same stdout, and would come before the port. And
`dev` would be stopped in a read for as long as the handlers load, taking no
saved fix and saying nothing.

So the line keeps its meaning, "the port is mine, connect now", and what
was wrong with it is gone: whoever connects is held and answered with a
page. When the server accepts is said by "listening on", at every `--log`, and by
the admin socket's `sidecars-status`, which `dev` asks as before.

## The callers the kernel holds

128 (`constants.listen_backlog`; Linux holds one more). One past them is
not refused: Linux leaves its connection unanswered, and the caller's own
kernel asks again after 1, 3 and 7 seconds. So a very busy site's visitor
waits a moment longer after a restart.

## What was refused

- **Hold the requests in the server** while a process starts. It would
  cover a later restart too, but takes the 128 places, needs a rule for
  mutations and streams, and is the queue the fault model decided against.
- **Listen only when the handlers are ready.** A proxy would try again, but
  a person who comes directly is refused, and a port that is taken is found
  late.
- **Stop at the first failure.** At a machine's boot a dependency can be a
  few seconds late.
