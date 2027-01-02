# Workers: how do I call an outside service?

A handler cannot wait. So it asks for a worker, the request is answered, and
the worker runs afterwards: it charges the card, sends the mail, shrinks the
picture.

**A worker carries, an action decides.** Settle the amount and the key in the
action that asks. Hand the answer on as it came, and read it in the action that
comes after. `kissly check` tests both, the worker against
[a service that fails](testing-check.md#workerstxt).

## A worker names an action when it is done

**Every run of a worker ends by naming one action, on every path.** There you
tell the person that it worked or did not, and write in the database that it
finished. Without one nobody can tell a worker that is done from one that is
lost. "Nothing found" and "already done" are answers too:
`if (!person) return action.reminder_not_wanted(ctx.id, {});`.

The build refuses a worker that names none. A run that returns without naming
one has failed.

## The four parts

```ts
// 1. create_order.ts: asks. Saved with the order, or neither is.
import { worker } from "kissly";

// [handle] .create_order
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute(`INSERT INTO orders (id, total_cents, payment_status, charge_key, asked_at)
    VALUES (?1, ?2, 'charging', ?1, ?3)`, [ctx.id, total, ctx.now], {});
  worker.charge_payment(ctx.id, { amount: total, key: ctx.id });
  return "ok";
}
```

```ts
// 2. charge_payment.ts: the worker, alone in its file.
import type { WorkerContext, ReadDb } from "kissly";
import { action } from "kissly";

// [worker] .charge_payment
// timeout 30s
// failed .payment_failed
export async function charge_payment(
  ctx: WorkerContext<{ amount: number; key: string }>, db: ReadDb,
) {
  const charge = await provider.charge(ctx.data.amount, { key: ctx.data.key, signal: ctx.signal });
  action.payment_answered(ctx.id, { status: charge.status, charge_id: charge.id ?? null });
}
```

```ts
// 3. payment_answered.ts: reads the answer.
// [prefetch] .payment_answered
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT payment_status FROM orders WHERE id = ?1", [ctx.id]) };
}

// [handle] .payment_answered
export function handle(ctx: HandleContext, db: WriteDb) {
  const status = ctx.prefetched.order?.payment_status;
  if (status !== "charging" && status !== "unknown") return "ignored";
  const known: Record<string, string> = { succeeded: "paid", declined: "declined" };
  // An answer nobody thought of is not a no.
  const payment = known[ctx.data.status] ?? "unknown";
  db.execute("UPDATE orders SET payment_status = ?2, charge_id = ?3 WHERE id = ?1",
    [ctx.id, payment, ctx.data.charge_id], { rows: 1 });
  return payment === "unknown" ? { status: "not_known", keep: true } : "ok";
}
```

```ts
// 4. payment_failed.ts: nobody knows whether the card was charged.
// [prefetch] .payment_failed
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT payment_status FROM orders WHERE id = ?1", [ctx.id]) };
}

// [handle] .payment_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.order?.payment_status !== "charging") return "ignored";
  db.execute("UPDATE orders SET payment_status = 'unknown' WHERE id = ?1", [ctx.id], { rows: 1 });
  return "ok";
}
```

- `"ok"` from the first action means asked for, not paid: the page says
  "Payment is being taken". When the answer must appear by itself, make that
  page [live](live-partial-updates.md).
- The actions of 3 and 4 have no route and no render. Their `visitor` and `user`
  are `null`: pass on who asked, if they need it.
- They read the row as it is now. Change nothing when it is not in the state you
  left it in: a person may have acted since.
- What to tell a person at each end, and how to test it:
  [outside services](outside-services.md).

## How a run ends

A worker runs at most once for each time it is asked for. **It is never run
again by itself.**

| The run | What the server runs |
|---|---|
| Returned after `action.x(...)` | `x` |
| Returned, and named no action | The failure action, `ended: "threw"`, "returned without naming an action" |
| Threw, or passed a limit | The failure action, `ended: "threw"` |
| Its time was up, its process died, the server or `dev` restarted | The failure action, `ended: "no_answer"` |
| Named `x`, and `x` threw or its write was refused | The failure action, `ended: "operation_failed"`, with what was named |

**None of the three means that nothing happened outside.** The card may have
been charged a moment before. So the failure action writes `unknown`, never "not
paid".

After `restore --as=trial` no worker runs until a start names it, and its failure
action is told `no_answer` at once:
[what a trial does not run](build-dev-deploy.md#what-a-trial-does-not-run).

Its `ctx.data`:

```ts
{ worker, ended, reason,         // `reason` is for a person: decide by `ended`
  data,                          // what the worker was given
  named: { operation, id, data } // with "operation_failed": keep the charge's id
}
```

`reason` can hold what your worker threw: do not show it to visitors.

**A status is an answer.** When `payment_answered` refuses, nothing is saved, the
failure action does not run, and the order stays `charging` for good. So refuse
only when nothing is left to do. Write down anything else, and keep it:
`return { status: "other_amount", keep: true };`.

**A failure action that fails is held** until you deploy a change or the server
restarts. The log says `dispatch held`.

## The key: so that nobody pays twice

A person presses "Try again", and the first charge may have gone through. The
service tells the two apart by a key that you send. Decide it in the action,
save it in the row, and pass it on:

- **After an outcome you do not know (`unknown`): the same key.** If the first
  charge went through, the service answers with that one.
- **After one you know (`declined`): a new key**, `ctx.random.id("charge_key")`.

The order's id does as the key only when an order is charged once in its life.
Never make the key in the worker: it would be new each time.

## Who tries again

- **Somebody waits**: they do. The page shows what happened, with a button for an
  action that sets `charging` and asks for the worker again.
- **Nobody waits**: a [cron](cron.md#ask-again-when-no-answer-came), with the same
  key.

**A failure action that asks for the worker again can send a second mail.**
Keep the key, and limit the tries by a count in the row.

Let a cron look for rows that hang as well, long after the timeout: a machine
that loses its power can lose the end of a run.

## The worker's own rules

- **`// timeout`**, required: `1s` to `10m`. Set what the job needs: a worker
  holds a process while it waits.
- **`ctx.signal`** is aborted when the time is up. Give it to what you wait on.
  5 seconds later the process is killed.
- **`action.<name>(...)` once on every path, written out in the worker's own
  function**, where the build reads it. No call, a second call, or a throw after
  it, is a failed run.
- **It may read**: `await db.query(...)`, up to 64 times. Each sees the database
  at that moment. Decide nothing on two reads that must agree: the action after
  reads them together.
- **It may not write**, and returns nothing.
- It may use the clock, randomness and `process.env`.
- Data goes as JSON, up to 4,080 bytes to a worker and 4,096 bytes from it.
  `undefined` throws: write `null`.

## Under `kissly check`

What the worker is given there:

- **Time is the test's.** While the worker only waits, `setTimeout`,
  `AbortSignal.timeout` and `Date` jump to its next timer, up to its `// timeout`.
  Once `ctx.signal` is aborted the clock is the machine's: a worker that waits
  or tries again then is killed 5 seconds later.
- **Each of the two tries is a new process**: a key made when the code is loaded
  is new at the second.
- **Files are read-only**, but a temporary folder (`TMPDIR`, `/tmp`). The
  project's `.env` is empty, and of your environment the worker gets `PATH`,
  `HOME` and `TMPDIR`.
- **`<kept out>`** stands for a value that may be a secret: every header but a
  few plain ones, and a field whose name says key, token, secret or password.

## When there is no room

- A handle asks for at most 4 workers; an action that a worker named, for 1.
- **Each worker has 16 places**, for what waits and what runs. A request that
  asks for one more is refused whole, and the person is told to try again. One
  worker's places are never another's.
- **A chain stays in its first worker's place.** If `charge_payment` ends in an
  action that asks for `send_receipt`, a slow mail service ends up refusing
  payments. Slow work that follows is a row that a cron reads.
- An action that asks for two kinds needs room for both. So write one cron for
  each kind of work.

How many run at once: [worker processes](build-dev-deploy.md#worker-processes).
A bar until the worker is done:
[Chaining actions](https://kissly.dev/docs/recipes/chaining-actions).
