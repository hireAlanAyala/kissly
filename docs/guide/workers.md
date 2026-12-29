# Workers: work that waits

A handler answers a request from what is already in the database. It
cannot wait for anything: no `await`, no call to another service (the
build refuses an `async` route, prefetch, handle or render). A worker
is where that work goes. The handler asks for it, the request is
answered, and the worker runs afterwards.

Charging a card, sending an email and resizing an image are the usual
cases.

**A worker carries, an action decides.** Settle the amount and the key in
the action that asks for the work. Hand the answer on as it came, and read
it in the action that comes after. `tiger-web check` tests every decision
in an action, and none in a worker.

## The parts

```ts
// create_order.ts
import type { HandleContext, WriteDb } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [handle] .create_order
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute(`INSERT INTO orders (id, total_cents, payment_status, charge_key)
    VALUES (?1, ?2, 'charging', ?1)`, [ctx.id, total]);
  worker.charge_payment(ctx.id, { amount: total, key: ctx.id });
  return "ok";
}
```

```ts
// charge_payment.ts
import type { WorkerContext, ReadDb } from "tigerweb-node";
import { action } from "tigerweb-node";

// [worker] .charge_payment
// timeout 30s
// failed .payment_failed
export async function charge_payment(
  ctx: WorkerContext<{ amount: number; key: string }>, db: ReadDb,
) {
  const order = await db.query("SELECT total_cents FROM orders WHERE id = ?1", [ctx.id]);
  if (!order) throw new Error(`order ${ctx.id} does not exist`);
  const charge = await provider.charge(ctx.data.amount, { key: ctx.data.key, signal: ctx.signal });
  if (charge.status === "succeeded") action.payment_charged(ctx.id, { charge_id: charge.id });
  else action.payment_declined(ctx.id, { reason: charge.reason });
}
```

```ts
// payment_charged.ts
import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .payment_charged
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT payment_status FROM orders WHERE id = ?1", [ctx.id]) };
}

// [handle] .payment_charged
export function handle(ctx: HandleContext, db: WriteDb): string {
  const order = ctx.prefetched.order;
  if (!order) return "not_found";
  if (order.payment_status !== "charging" && order.payment_status !== "unknown") return "ignored";
  db.execute("UPDATE orders SET payment_status = 'paid', charge_id = ?2 WHERE id = ?1",
    [ctx.id, ctx.data.charge_id]).expectRows(1);
  return "ok";
}
```

1. **The dispatch.** `worker` is imported from the SDK.
   `worker.charge_payment(id, data)` asks for the worker of that name.
   It returns nothing and does nothing yet: it is recorded together
   with the handler's writes. Either the order and the request for its
   charge are both saved, or neither is. If the handler throws, or one
   of its writes is refused, the request fails and the worker is never
   run. So `"ok"` here means that the charge was asked for, not that the
   card was charged: the page says "Payment is being taken".
2. **The worker**, `[worker] .charge_payment`: one `async` function,
   and nothing else. It may `await`, call other services, and read the
   database (`db.query`, `db.queryAll`). It cannot write. It ends by
   naming the action that records what happened:
   `action.payment_charged(id, data)`.
3. **The action it names**, here `payment_charged` or
   `payment_declined`: an ordinary action, a `[prefetch]` and a
   `[handle]` in a file of its own. The server runs it once the worker
   has returned. Its prefetch reads the rows as they are then, and its
   handle writes.
4. **The failure action**, named by `// failed .payment_failed`: an
   ordinary action too. The server runs it instead when the worker
   could not say what happened (below).

Workers are written in TypeScript; the build refuses a `[worker]` in a
Zig file. A worker has no `[route]`, `[prefetch]`, `[handle]` or
`[render]` of its own, and the build refuses one. A page that shows
the order sees the payment because the named action's writes are
saved; make that page [live](live-partial-updates.md) and it is sent
again when they are.

## What each part is given

| | |
|---|---|
| `worker.<name>(id, data)` | `id`: the 32 hex characters of the thing the work is about (the order). `data`: an object, sent as JSON; `{}` when there is none |
| The worker's `ctx` | `ctx.id` and `ctx.data`: what the dispatch passed. `ctx.signal`: an `AbortSignal`, aborted when the worker's time is up ("How long a worker may run"). No `now` and no `random`: a worker runs outside any action, and may read the clock and use the platform's randomness |
| `action.<name>(id, data)` | `id`: 32 hex characters, usually `ctx.id`. `data`: an object, sent as JSON; `{}` when there is none |
| The named action's `ctx` | `id` and `data`: what the worker passed to `action`. `now`: the time of this action, taken when it starts; not the time of the request that dispatched the worker ([`now`](prefetch.md#the-time-now)). `random`: its own ([`random`](prefetch.md#randomness-random)). `visitor` and `user`: `null` |
| The failure action's `ctx` | `id`: the id that was dispatched. `data`: `{ worker, ended, reason, data }`, and `named` when the action the worker named did not commit (below). The rest as for a named action |

A named action and a failure action read what they were given
from `ctx.data`, as every other `prefetch` and `handle` does, and as
the worker's own `ctx` does.

Nothing checks the shape of what a worker passes to `action` before
the named action reads it. Both ends are your code: read `ctx.data` as
you would any input, and let the handle return a status when a field
is missing.

## How a run ends, and what runs after it

A worker's function runs at most once for a dispatch. It ends in one
of these ways, and the server then runs what the table says:

| The run | What the server runs |
|---|---|
| Returned after `action.x(...)` | `x`, with the id and data the worker gave. Whatever status `x` answers, the dispatch is done ([a refusal too](#when-the-named-action-refuses)) |
| Returned having named no action | Nothing. The dispatch is done |
| Threw, or broke a rule or a limit below | The failure action, with `ended: "threw"` |
| Its time was up, or its process ended under it | The failure action, with `ended: "no_answer"` |
| Returned after `action.x(...)`, and `x` did not commit | The failure action, with `ended: "operation_failed"` and what was named |

A worker that has nothing to record may return without naming an
action: a run may be ephemeral. A decline is the worker's own
answer (`payment_declined`), not a failure: failure means the worker
did not get to answer, or its answer could not be recorded.

### When the named action refuses

A status other than `ok` is an answer, so the dispatch is done. Nothing the
action wrote is saved, and **the failure action does not run**. If
`payment_charged` turns away a payment it finds odd, the order stays
`charging` for good, and nobody is told.

So let it turn away only what needs nothing more. Anything else it writes
down, and says `keep: true` on that return, which saves what a refusal
writes:

```ts
// [handle] .payment_charged
export function handle(ctx: HandleContext, db: WriteDb): string | { status: string; keep: true } {
  const order = ctx.prefetched.order;
  if (!order || order.payment_status === "paid") return "ignored";   // nothing is left to do
  if (ctx.data.amount !== order.total_cents) {
    db.execute("UPDATE orders SET payment_status = 'odd', charge_id = ?2 WHERE id = ?1",
      [ctx.id, ctx.data.charge_id]).expectRows(1);
    return { status: "other_amount", keep: true };                   // a person looks at it
  }
  db.execute("UPDATE orders SET payment_status = 'paid', charge_id = ?2 WHERE id = ?1",
    [ctx.id, ctx.data.charge_id]).expectRows(1);
  return "ok";
}
```

And let a [cron](cron.md) look for what hangs all the same: a machine that
loses its power can lose the end of a run. Save when the worker was asked
for (`asked_at`), and take a time far past its `// timeout` and any wait for
a process:

```ts
// [handle] .find_stuck
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute("UPDATE orders SET payment_status = 'unknown' WHERE payment_status = 'charging' AND asked_at < ?1",
    [ctx.now - 3_600_000]).expectRows("any");
  return "ok";
}
```

`unknown` is where a charge with no answer goes too, so what
[puts that right](#when-no-answer-came-and-nobody-presses-try-again) puts
this right.

### The failure action

Every worker says, directly under its annotation, which action runs
when it fails:

```ts
// [worker] .charge_payment
// timeout 30s
// failed .payment_failed
```

The build refuses a worker without `// failed`. There is no way to opt
out: a worker that truly has nothing to undo still records that it
failed, in your own tables, where a person or a [cron](cron.md) can
find it.

The failure action is given, as its `ctx.data`:

```ts
{
  worker: "charge_payment",            // the worker that failed
  ended: "operation_failed",           // "threw", "no_answer" or "operation_failed"
  reason: "...",                       // why, in words
  data: { amount: 1999, key: "..." },  // what was dispatched, unchanged
  named: {                             // only with "operation_failed":
    operation: "payment_charged",      //   what the worker named (the key keeps the server's word),
    id: "...",                         //   its id,
    data: { charge_id: "ch_..." },     //   and its data, unchanged
  },
}
```

and the id that was dispatched as its `id`. Several workers may name
the same failure action (`// failed .job_failed` on each), and
`worker` says which one failed. Its type is `WorkerFailure`, from the
SDK.

```ts
// [prefetch] .payment_failed
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT payment_status FROM orders WHERE id = ?1", [ctx.id]) };
}

// [handle] .payment_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.order?.payment_status !== "charging") return "ignored";
  db.execute("UPDATE orders SET payment_status = 'unknown' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
```

What `ended` tells you, and what it does not:

- **`"threw"`**: the worker threw, failed an `assert` (caught or not:
  [a rule about rows](where-a-rule-goes.md)), broke a rule of `action` (a
  second call, a throw after the call, a returned value: "Naming the
  action"), or passed a limit (a query too many). `reason` is what it
  threw and the line it threw at, as the server's log and the failure
  record have it ([When something fails](failures.md)). A `db.query`
  that did not run throws with what the database said, so that is there
  too: `db.query: no such column: qty: SELECT qty FROM ...`.
- **`"no_answer"`**: the worker's time was up, or its process ended
  under it: a crash, the server killing it after its timeout, `dev`
  reloading your change, the server restarting.
- **`"operation_failed"`**: the worker returned and named an
  action, and that action did not commit: its handle threw, its
  answer was refused, a query or a write failed, or its sidecar died
  or ran out of time under it twice. The worker did its work outside;
  only recording it failed. `named` is what it named, so that what it
  learned (a charge's id) is not lost: keep it on the row.
- **None of the three means nothing happened outside.** A worker that
  threw may have thrown after the payment service took the money, and
  one that did not answer may have been cut off just after. So write
  the failure action to leave the row in a state you can check later
  against the service, as `unknown` above, not one that says the charge
  never happened.

`reason` is for a person: keep it on the row, or show it where you look
at failed jobs. Do not decide by its words, which may change; `ended` is
for that. It can hold anything your worker put in what it threw, so do
not show it to your users. It is never empty: when nothing was thrown it
says what the server knows (``it is stopped: it did not end within
its `// timeout`, 30000 ms``).

The dispatched `data`, the named `data` and the framework's fields
beside them make its data larger than what was dispatched: up to 9,652
bytes. The framework makes room for that in a project with a worker,
whatever its `body_max`; you set nothing.

### When an action is sent again

The action the worker named, or its failure action, is sent
again (never the worker) when it did not commit and that was not its
doing: the request process ended under it, or it ran out of time.
Twice at most: at the second loss a named action counts as not
committed (the failure action runs, with `"operation_failed"`), and
a failure action is held, as below. A handle is not sandboxed: one
that does I/O against the rules (a `fetch` in a handle) would repeat it
when its action is sent again.

### When the failure action fails too

If the failure action does not commit (its handle threw, its
answer or a write was refused), the dispatch is **held**: the server
writes an error to its log (a line with `dispatch held`, naming the
worker and the dispatch) and a failure record, and sends the failure
action again only when a request process with other code connects
(you deployed a fix) or the server restarts. Until then it waits, and
the metrics line counts it (`worker dispatches held`). A failure is
recorded in your tables exactly once, by the failure action that
commits. Each worker's held dispatches have places of their own (16), and
do not take places from new requests'.

## Naming the action: `action`

`action` is imported from the SDK, as `worker` is. Its rules:

- **One call per run.** A second call fails the run, even if the
  worker catches what it throws: the failure action runs with
  `"threw"`. So does a throw after the call: the recorded call is
  dropped. A run has one outcome.
- **The call is a record.** It returns nothing and runs nothing. The
  server takes it when the function has returned, and submits it once.
  Where the call stands in the function decides nothing about when the
  action runs.
- **A worker returns nothing.** Its result is the action it names.
  A worker that returns a value fails its run, so that a worker written
  to return its result does not quietly do nothing.
- **It is written in the body of the worker's own function**, and
  called before the function returns:
  `action.payment_charged(ctx.id, { ... })`. Not in a helper
  function, not in a route, prefetch, handle or render: the build
  refuses a use anywhere else. Not in a callback that runs after the
  worker has returned (a timer, an event a library emits later): the
  SDK refuses a call that is not inside a running worker, or that comes
  after its worker has ended, and that run has already ended. Call it
  from the worker's own code, after the `await` that gave you the
  answer.
- **The name is written out.** `action[name](...)`, and an
  `action` stored, renamed or passed to a function, are build
  errors. That is what lets the build, and you, see every action a
  worker can name by reading it. `action` is a taken name in
  handler files, as `worker` is: call your own variables something
  else. A member (`ctx.action`, `failure.worker`) and the word in a
  string are not affected.
- **The build knows the names.** A worker that names an action that
  does not exist, that is a worker or a cron, that is `// live`, or
  whose `[handle]` is skipped is a build error. So is a worker that
  names a failure action (`action.payment_failed(...)`): to fail,
  throw.
- **The data is taken when you call**, as JSON, at most 4,096 bytes.
  Changing the object afterwards changes nothing. Over the limit, or
  with an id that is not 32 hex characters, the call throws and the
  run fails.
- **Nothing in it is `undefined`.** JSON leaves `undefined` out, and
  writes `NaN` and `Infinity` as `null`, without a word: an amount
  misspelt here would be missing there. So a value like that, however
  deep in the data, throws at the call (`action.payment_charged: the
  data's charge_id is undefined, which JSON cannot carry; write null if
  empty is meant`), and the same in `worker.<name>(id, data)`. Say
  `null` for a field a provider may leave out:
  `{ receipt: charge.receipt ?? null }`.

### The action a worker names

It is an ordinary action with a `[prefetch]` and a `[handle]`. When
the server submits it:

- **It enters at its prefetch**, with the id and data the worker gave.
  No route runs. Its prefetch reads the rows as they are now, after
  whatever happened while the worker ran.
- **It has no visitor and no user.** Nobody is asking. If it needs to
  know who started the work, the handle that dispatched the worker
  passes that in the dispatch's data, and the worker passes it on.
- **Nothing renders it.** No browser waits for it. A live page that
  read what it writes is sent again.
- **It always writes a log entry and takes the turn of a write**, even
  when its handle writes nothing: its entry is what says the dispatch
  is done.
- **Its handle may dispatch the next worker, one and no more.** It
  takes the place of the worker that named it, so it never waits for
  room. A second `worker` call in it throws, and the action does
  not commit: for a named action, the failure action runs with
  `named`. To start several workers from what a worker found, write
  rows and let a cron dispatch them
  ([the batch pattern](cron.md#the-batch-pattern)).

Such an action may also have an address of its own (a `[route]`
and a `[render]`): requested by a browser it routes and renders as any
request does; submitted by a worker it does neither. One without an
address may not have a `[render]`. It cannot be `// live`.

Write its handle to change nothing when the row is not in the state
the worker was dispatched for (`payment_status = 'charging'`): it reads
the row as it is now, and a person may have acted on it since.

## How long a worker may run

Every worker says how long it may run, directly under its annotation,
before the function:

```ts
// [worker] .process_image
// timeout 2m
// failed .image_failed
export async function process_image(ctx: WorkerContext<{ url: string }>, db: ReadDb) {
```

A whole number and its unit, `s` for seconds or `m` for minutes, with
no space between them: `// timeout 45s`, `// timeout 5m`. From 1 second
to 10 minutes. The build refuses a worker without one, anything else
(`500ms`, `1.5m`, `2h`, `0s`, `11m`), a second `timeout` for the same
worker, and a `timeout` on a route, prefetch, handle or render: those
have one limit, 5 seconds, which you cannot change. Work that takes
longer than that belongs in a worker. Between a worker's annotation
and its function only `// timeout` and `// failed` may stand: the build
refuses any other comment there, and says to write it above the
annotation.

The clock starts when the server hands the worker to a worker process
("Worker processes", below), not when it was dispatched. When the time
is up:

1. The run has ended, as `"no_answer"`, and its failure action can
   run at once. Nothing the worker sends afterwards is read: not a
   query, not its call to `action`.
2. `ctx.signal` is aborted. Pass it to what the worker waits on
   (`fetch(url, { signal: ctx.signal })`, a client library's own
   option) so that it stops cleanly. A query after the abort rejects.
3. If the function has not settled 5 seconds later, the server kills
   its process and another is started. Your worker is stopped either
   way: a worker that ignores the signal, or never returns, does not
   keep its process. One that settles in time does not keep it
   either: its process is replaced ("Worker processes", below).

So `"no_answer"` means "no answer arrived in time", not "the work did
not happen". A charge that was slow to answer may have gone through at
the service before the worker was stopped. Look it up by its
idempotency key ("Naming what the worker does", below).

A long limit has a cost: a worker holds a worker process for as long
as it runs. A worker waiting on a service that has gone down holds its
process for its whole limit. Set the limit to what the job needs, not
to the most it might ever need.

## Worker processes, and what waits when they are busy

Workers run in processes of their own, started beside the sidecar that
answers requests, with the same `start` hook and `TIGERWEB_ROLE=worker` in their
environment. A worker process runs one worker at a time and no request
handler. That is what lets the server stop exactly one run, by killing
its process, without failing a request or another worker.

| | Worker processes |
|---|---|
| `tiger-web start` | 6, or `--workers=<n>`, 1 to 16 |
| `tiger-web dev` | 2 |
| A project with no worker | none, whatever the flag |

`--workers=0` on a project with workers is refused at start. Each
process is a runtime of its own, with its memory: more processes run
more workers at once and cost more memory.

A run that fails keeps its process, whatever failed: it threw, an
`assert` failed, or the SDK refused a limit at a call. The
process runs the next worker as it does after a run that returned. Its
record says which it was (`class` in `tiger-web failures`), and its
failure action is told `ended: "threw"` for each. Two kinds of run leave
their process: one the server stopped (its time was up, or it asked a
query too many), whose function may still be running, and one whose
answer is not one the SDK gives (the SDK cannot vouch for itself). The
server replaces that process with a fresh one before it runs another
worker. A timer or module state a run leaves behind can reach into the
next run whether it failed or not; `tiger-web replay --all` is what
finds a handler that depends on it.

**One worker uses the processes no other needs, and leaves some free.**
Its first run needs a free process and no more. Its second starts only if
one is still free after it, and each after that only if two are. So one
busy worker runs four times at once in the six, and another worker's run
finds a process at once:

| `--workers` | One worker alone runs |
|---|---|
| 1 or 2 (`dev` has 2) | once at a time |
| 3 or 4 | 2 at once |
| 5 | 3 at once |
| 6, the default | 4 at once |
| more | all but two |

Two things follow:

- **Beside a worker whose service is silent, another runs one at a
  time.** The silent one holds four of the six until its `// timeout`
  ends a run. The next worker has a process, and its second run would
  take the last one, so it waits. More processes do not help here, as the
  silent one takes all but two of any number: a short `// timeout` does.
- **A process that died is not free until another is started in its
  place**, a moment later. Until then a run may wait that would not.

When no process is free for it:

- **A dispatch waits.** It is kept until a process is free for it. Its
  timeout counts from when it is handed to a process, so the wait does
  not use up its time.
- **Each worker has 16 places**: at most 16 dispatches of one worker
  wait, run or are being recorded at once. A request whose handler asks
  for one more is refused and nothing of it is saved: the user gets the
  framework's failure page, saying nothing was changed and to try
  again. A cron whose handler does is put off to its next
  interval. The log says which worker was full:

  ```
  worker.charge_card, 1 more, and its 16 places are taken: 16 wait, run or are being recorded.
  ```

- **The oldest dispatch runs first** when a process comes free. One
  whose worker has to leave the free processes to others is passed over.
- **If no worker process is running at all**, dispatches wait without
  end, the places fill, and from then on every request that
  dispatches is refused the same way.

**One slow service does not stop the others.** With a card company that
never answers, `charge_card` fills its own 16 places and runs in four of
the six processes. A sign-in code is still sent, and a booking that asks for
no worker is still taken. What each worker needs of you is a short
`// timeout` when its service should answer quickly: it is what frees its
places. Three things to know:

- **A chain stays in its first worker's place.** An action a worker
  named, or a failure action, may ask for one more worker, of any kind,
  and is never refused for room: that worker takes the place its own
  worker had. So when `charge_card` ends in an action that asks for
  `send_receipt`, a slow mail service holds places of `charge_card`, and
  in the end refuses payments. Slow work that follows belongs in a row
  that a [cron](cron.md) reads, not in a chain.
- **An action that asks for two kinds needs room for both.** It is
  refused whole when either is full. A cron too, so write one cron for
  each kind of work that is owed: one that sends mail and refunds money
  does neither while the mail service is down.
- **Three silent services at once can hold every process**, and then the
  rest wait. Two cannot. More processes do not change this, they only make
  it take more runs: what ends it is a short `// timeout`.

## A worker's reads

`db.query` and `db.queryAll` follow the rules of a prefetch's queries:

- **The second parameter is named `db`**, and `db` is only called:
  `db.query(...)` or `db.queryAll(...)`. It cannot be renamed, passed
  on, stored or destructured. That is what lets the build see every
  query a worker makes.

- **The SQL is written out**, one string literal, with `?1`, `?2` for
  its parameters, given as one list after it, `[]` when there are
  none. A template with `${...}`, a variable, or SQL put
  together from pieces is a build error.
- **A `db.queryAll` ends with `LIMIT` and a number**, as in a
  [prefetch](prefetch.md).
- **`db.query` is for one row.** A query that returns a second row
  fails the read: the promise rejects, and unless the worker catches
  it, the run ends `"threw"`. Use `db.queryAll` for several.
- **A row has the columns its SQL returned.** Reading another throws,
  as in a handler ([prefetch](prefetch.md)): ``a row of `SELECT
  total_cents FROM orders WHERE id = ?1` has no column "total"; it has
  total_cents``. An empty column is `null`. `ctx.data` is JSON, and a
  name it does not have is `undefined`.
- **A whole number past 9007199254740991 fails the read**, as in a
  handler, and unless the worker catches it, the run ends `"threw"`:
  read it as text ([prefetch](prefetch.md)).
- **It may ask SQLite for the time and for randomness** (`'now'`,
  `random()`), which a handler's SQL may not: a run is not run again.
- **At most 64 queries per run**, of at most 4,096 bytes each. The
  65th is not run, and fails the run, `"threw"`: the run has ended,
  and the worker is stopped as when its time is up (`ctx.signal` is
  aborted; 5 seconds to settle, or its process is killed).

They run one after another, as the worker awaits each, and **they are
not one snapshot** of the database. Each sees what is committed when
it runs: a request that commits between two reads is seen by the
second and not by the first. A worker is not a prefetch. Decide
nothing in the worker that needs two rows to agree; the action it
names reads the rows again, together, in its prefetch, and decides
there.

## No automatic retries, and what a restart does

The server never runs a worker again by itself. Every way a run can
be cut off ends it, and its failure action runs. How each run ended
is written to the log as it ends, so a restart keeps it:

- **The worker's process ends** while it runs (a crash, a kill after
  its timeout): `"no_answer"`. Another process is started; the worker
  is not given to it.
- **The server stops** with dispatches not done: at its next start each
  whose run had ended is sent what it ended with (the action it
  named, with its id and data, or its failure action), and each
  whose run had not ended (or not started) ends `"no_answer"`, and its
  failure action runs. The worker is not run again.
- **`tiger-web dev` and a change you save.** A change to a handler
  restarts the worker processes as well as the sidecar. A worker that
  was running is cut off: it ends `"no_answer"` and its failure
  action runs. A slow worker you are trying out under `dev` will
  often end this way.

Where somebody waits for the work, a retry is theirs. The failure action
writes the failure into your own tables, the person's page shows it (a
live page without a reload) with a way to try again, and trying again is
a new request and a new dispatch. In the example shop, a pending order whose payment is
`unknown` or `declined` shows a button that posts to
`/orders/:id/retry_payment`, whose handle sets it `charging` again and
dispatches `charge_payment`. Where nobody waits, a cron tries again
([below](#when-no-answer-came-and-nobody-presses-try-again)).

## Naming what the worker does, for the service it calls

A worker can be cut off after the service did its work and before the
answer was recorded, and a person may then press "try again". The
service has to be able to tell "the same charge again" from "another
charge". That is what an idempotency key is for, and it has to name
the one attempt being made: not the dispatch that carries it, and not
only the thing it is done to.

**The key of an attempt outlives a person's retry.** A retry after an
outcome you do not know (`unknown`) is a new dispatch, and must reach
the service with the key of the attempt it repeats: if the first
charge went through, the service answers with that charge, and the
customer is not charged twice. A retry after an outcome you do know
(`declined`) is a new attempt, with a new key: the old key would be
answered "declined" again.

So the key is decided in a handle, saved in the row, and passed in the
dispatch:

```ts
// [handle] .retry_payment
export function handle(ctx: HandleContext, db: WriteDb): string {
  const order = ctx.prefetched.order;
  if (!order) return "not_found";
  if (order.status !== "pending") return "order_not_pending";
  if (order.payment_status !== "unknown" && order.payment_status !== "declined") {
    return "not_retryable";
  }
  let key = order.charge_key;                  // unknown: the same attempt again
  if (order.payment_status === "declined") {   // declined: a new attempt
    key = ctx.random.id("charge_key");
    db.execute("UPDATE orders SET charge_key = ?2 WHERE id = ?1", [ctx.id, key]).expectRows(1);
  }
  db.execute("UPDATE orders SET payment_status = 'charging' WHERE id = ?1", [ctx.id]).expectRows(1);
  worker.charge_payment(ctx.id, { amount: order.total_cents, key });
  return "ok";
}
```

The worker passes `ctx.data.key` to the service, as above. The rule:
the key is the same for every dispatch that repeats one attempt, and
different for every other attempt. Do not make the key in the worker
(a random value or the time there is new on every dispatch), and do
not take the dispatch alone as the attempt: a person's retry is
another dispatch of the same attempt.

The order's id is enough as the key only when an order is charged once
in its life and a decline is final. When the same order can be
charged, refunded or emailed more than once, give each its own
identity, decided in the handle that asks for the work and saved with
it (a refund's row id), and pass it in the data.

The framework does not hand the worker an identity of its own for the
attempt, on purpose: only you know what counts as "the same effect".

## When no answer came, and nobody presses "try again"

A cron does it. Which way depends on whether the work is still wanted.

A cron that looks for work by its age must call it lost only at an age
longer than the worker's timeout. One that calls a worker of
`// timeout 30s` lost after 20 seconds asks a second time for work that
is still running.

### Still wanted: ask again, with the same key

If the first charge went through, the answer is that charge. If it did not,
this one does:

```ts
// [cron] .ask_again
// every 1m

// [prefetch] .ask_again
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    unknown: db.queryAll(`SELECT id, total_cents, charge_key FROM orders
      WHERE status = 'pending' AND payment_status = 'unknown' ORDER BY asked_at, id LIMIT 4`, []),
  };
}

// [handle] .ask_again
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const order of ctx.prefetched.unknown) {
    db.execute("UPDATE orders SET payment_status = 'charging', asked_at = ?2 WHERE id = ?1",
      [order.id, ctx.now]).expectRows(1);
    worker.charge_payment(order.id, { amount: order.total_cents, key: order.charge_key });
  }
  return "ok";
}
```

### Not wanted any more: look it up, and do not charge

The customer cancelled while the charge was `unknown`. `ask_again` would now
take money for nothing, so its query leaves cancelled orders out, and
another cron asks only what became of the charge:

```ts
// [cron] .look_up_charges
// every 1m

// [prefetch] .look_up_charges
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    open: db.queryAll(`SELECT id, charge_key FROM orders
      WHERE status = 'cancelled' AND payment_status = 'unknown' ORDER BY looked_at, id LIMIT 4`, []),
  };
}

// [handle] .look_up_charges
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const order of ctx.prefetched.open) {
    db.execute("UPDATE orders SET payment_status = 'looking', looked_at = ?2 WHERE id = ?1",
      [order.id, ctx.now]).expectRows(1);
    worker.find_charge(order.id, { key: order.charge_key });
  }
  return "ok";
}
```

```ts
// Asks, and never charges.
// [worker] .find_charge
// timeout 10s
// failed .find_charge_failed
export async function find_charge(ctx: WorkerContext<{ key: string }>, db: ReadDb) {
  const charge = await provider.find(ctx.data.key, { signal: ctx.signal });
  if (charge === null) action.charge_not_found(ctx.id, {});
  else action.charge_found(ctx.id, { charge_id: charge.id });
}
```

`charge_found` writes `refund_due` and the charge's id: that money is owed.
`find_charge_failed` writes `unknown`, so the next run looks again.

**"Not found" may mean "not arrived yet".** A charge that was sent a moment
ago can still be on its way. Believe it only when the question was asked long
after the charge was:

```ts
// [handle] .charge_not_found
export function handle(ctx: HandleContext, db: WriteDb): string {
  const order = ctx.prefetched.order;
  if (order?.payment_status !== "looking") return "ignored";
  // Soon after it was sent, a charge may be on its way still.
  const believed = order.looked_at >= order.asked_at + 3_600_000;
  db.execute("UPDATE orders SET payment_status = ?2 WHERE id = ?1",
    [ctx.id, believed ? "none" : "unknown"]).expectRows(1);
  return "ok";
}
```

An hour is this example's. How long it must be is for the service to say.

### For days, with longer and longer pauses

A mail says that a class is cancelled, and the mail service is down. Nobody
will press a button, and five tries in three minutes are not enough. Keep in
the row when to try next, and let each failure move it further away:

```ts
const minute = 60_000, hour = 60 * minute, day = 24 * hour;

// [prefetch] .mail_failed
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { mail: db.query("SELECT state, tries, written_at FROM mails WHERE id = ?1", [ctx.id]) };
}

// [handle] .mail_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  const mail = ctx.prefetched.mail;
  if (mail?.state !== "sending") return "ignored";
  // After one minute, then two, four, eight, and from then on every hour.
  const pause = Math.min(minute * 2 ** (mail.tries - 1), hour);
  const state = ctx.now + pause < mail.written_at + 3 * day ? "due" : "given_up";
  db.execute("UPDATE mails SET state = ?2, send_at = ?3 WHERE id = ?1", [ctx.id, state, ctx.now + pause]).expectRows(1);
  return "ok";
}
```

```ts
// [cron] .send_mails
// every 30s

// [prefetch] .send_mails
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    due: db.queryAll("SELECT id FROM mails WHERE state = 'due' AND send_at <= ?1 ORDER BY send_at, id LIMIT 4",
      [ctx.now]),
  };
}

// [handle] .send_mails
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const mail of ctx.prefetched.due) {
    db.execute("UPDATE mails SET state = 'sending', tries = tries + 1 WHERE id = ?1", [mail.id]).expectRows(1);
    worker.send_mail(mail.id, {});
  }
  return "ok";
}
```

- **It ends.** Say after how long the work is no use, and show what was
  `given_up` on a page that somebody reads.
- **Work that is not wanted any more is taken back.** The action that makes
  a mail untrue sets it to `dropped`, also one that is `sending`: the first
  line of `mail_failed` then lets it rest.
- **A mail may arrive twice**, when it went out and the answer was lost. Give
  the service the mail's id as the key, if it takes one.

## Other rules

- **The build knows the names.** `worker.charge_paymnet(...)` with no
  `[worker] .charge_paymnet` is a build error.
- **The dispatch is written in the `handle` that makes it.** Not in a
  helper function, not in `route`, `prefetch`, `render` or a worker,
  and `worker` cannot be renamed, passed to a function or stored. Each
  of those is a build error. That is what lets the build, and you, see
  every worker a handler can start by reading the handler. It also
  means `worker` is a taken name in handler files, except as a member
  (`failure.worker`), and a `worker` imported from another module is
  refused.
- **The SDK is imported by name**, and only that way:
  `import { worker, action } from "tigerweb-node"`. A namespace or
  default import, `require`, `import()`, `export ... from` and a subpath
  are build errors, because the build could not see the names through
  them.
- **What you pass is taken when you call.** Changing the object
  afterwards does not change what the worker receives.

## When the server cannot write its log

The server records every dispatch in its log (`tiger_web.db.wal`), and what
resolved it. A disk with no room for it only delays things: the server
[takes no saves](build-dev-deploy.md#when-it-stops-saving) until there is
room, and a worker's result waits with it. If a write to that file fails
for any other reason (a disk that fails) the server keeps serving, but no worker's work goes on until
you restart it. Nothing of a worker's is saved without its record:

- **a request whose handler calls `worker` is refused.** Nothing of it
  is saved, and the user gets the framework's failure page saying
  nothing was changed and that trying again will not help. That
  includes the request whose own record failed to be written. Such a
  request could not be recorded: had it been accepted, its worker
  would be lost without a trace if the server stopped before it
  finished. Requests that ask for no worker are served as usual. A
  [cron](cron.md) whose handler asks for a worker is refused too, and
  runs again at its next interval;
- **no worker starts, and no action a worker's run came to is
  sent.** They wait for the restart, which sends each once. A worker
  already running when the write failed runs to its end, but its end
  cannot be recorded: at the restart it counts as cut off
  (`"no_answer"`), and its failure action runs.

The server's log output says so when it happens (`write failed ... the
server keeps running without its log`), at every refused request
(`handle refused: no log`), and repeats `running without the log since
op ...` with counts for as long as it lasts. Watch for those lines;
free the disk and restart the server.

The next start, and every start after it, says that the log has a
hole (`log gap`): the entries after the failure are missing. No worker
work is missing with them: none was saved without its record.

## What the server checks when it starts

Before it takes a request, the server reads its log against the
database.

- **A dispatch counts only for work the database holds.** If the
  server died while saving an order and its request for a charge, and
  the order was not saved, nothing runs for it at the next start. The
  log entry that asked for it is moved to a file beside the log
  (`tiger_web.db.wal.aside-...`). It is kept for you to read; the server
  never reads it again.
- **A dispatch counts as done only when the writes of the action
  that resolved it are saved.** A dispatch that is not done keeps how
  its run ended, if the log has it, and what that calls for is sent;
  one whose run had not ended is ended `"no_answer"`, and its failure
  action runs. Its worker is not run again.
- **The log has to be this database's.** A log that belongs to another
  database, or to another past of this one, stops the server before it
  does anything (see "When it refuses to start" in
  [build, dev, deploy](build-dev-deploy.md)).

What it cannot do, and you should plan for:

- **Find a request for work that was never written down.** When a
  machine failure took the log's end, the server knows that something
  is missing and says so at every start.
  Nothing runs for those dispatches, not even their failure
  actions. Their rows stay as the first handler left them, so give
  such rows a state and a time you can search for (`payment_status =
  'charging'` and older than a minute), and let a [cron](cron.md) look
  for them.
- **Keep what the machine lost.** The server does not force each
  request to disk before it answers. A process that dies loses
  nothing. A machine that loses power, or whose kernel crashes, can
  lose the last seconds of what was answered: an order the client was
  told was saved may be gone. It can also lose the record that a
  dispatch was done while keeping the writes that did it: the failure
  action then runs at the next start, after the named one.
- **Take back what a worker did.** If the worker charged the card and
  the machine failed before the order reached disk, the charge exists
  and the order does not. An idempotency key stops a second charge; it
  does not undo the first. Use a key you can look up at the service, so
  the two can be compared afterwards.

## Limits

| | |
|---|---|
| Calls to `worker` in one `handle` | 4; 1 in the handle of an action a worker named, or of a failure action |
| A dispatch's `data`, as JSON | 4,080 bytes |
| Calls to `action` in one run | 1 |
| Its `data`, as JSON | 4,096 bytes |
| A failure action's `data` | up to 9,652 bytes, whatever the project's `body_max`: the framework makes room |
| A worker's SQL | 4,096 bytes per query |
| Queries by one run | 64 |
| Time a worker has | its own `// timeout`, 1 second to 10 minutes, required |
| Past it, before its process is killed | 5 seconds |
| Worker processes | 6 under `start` (`--workers`, 1 to 16), 2 under `dev` |
| Processes one worker runs in at once | all that are free, but its second run leaves one free and each after that two: 4 of 6 alone |
| Dispatches of one worker waiting or running at once | 16, and 16 more held. Past that, the request whose handler asks for one more is refused and nothing of it is saved: the user gets the framework's failure page, saying nothing was changed and to try again |

Past the first two the call throws, in the handler that made it.

For a page that shows a loading bar until the worker is done, see the
recipe [Chaining actions](https://kissly.dev/docs/recipes/chaining-actions).
