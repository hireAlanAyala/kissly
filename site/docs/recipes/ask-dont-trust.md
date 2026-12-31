# Ask, don't trust

**Sometimes another service tells you something happened.** A payment went through. A parcel arrived. A document was signed.

**So: treat the message as a reason to look, never as the answer.** Anyone can send you "order 7 is paid". Only the bank knows.

## The chain

The message arrives. Find the order, and go and ask:

```ts
// [route] .bank_event
// match POST /bank
export function route(req) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  return { data: { charge: String(sent?.charge) } };
}

// [prefetch] .bank_event
export function prefetch(ctx, db) {
  return {
    order: db.query(`SELECT id, charge_id, payment FROM orders
      WHERE charge_id = ?1`, [ctx.data.charge]),
  };
}

// [handle] .bank_event
export function handle(ctx, db) {
  const { order } = ctx.prefetched;
  if (order?.payment === "charging") {
    worker.ask_bank(order.id, { charge: order.charge_id });
  }
  return "ok";
}

// [render] .bank_event
export function render(ctx, page) {
  page.html(`<p id="received">Received.</p>`, {});
}
```

The worker carries the question, and brings back the answer:

```ts
// [worker] .ask_bank
// timeout 30s
// failed .bank_silent
export async function ask_bank(ctx) {
  const answer = await bank.get(ctx.data.charge);
  action.payment_answered(ctx.id, answer);
}
```

An action decides what the answer means:

```ts
// [prefetch] .payment_answered
export function prefetch(ctx, db) {
  return {
    order: db.query("SELECT payment FROM orders WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .payment_answered
export function handle(ctx, db) {
  if (ctx.prefetched.order?.payment !== "charging") return "settled";
  const known = { succeeded: "paid", declined: "declined" };
  const payment = known[ctx.data.status];
  if (!payment) return "still_open";
  db.execute("UPDATE orders SET payment = ?2 WHERE id = ?1",
    [ctx.id, payment]).expectRows(1);
  return "ok";
}
```

Messages get lost. A cron asks about every payment that has waited too long:

```ts
// [cron] .ask_again
// every 1m

// [prefetch] .ask_again
export function prefetch(ctx, db) {
  return {
    open: db.queryAll(`SELECT id, charge_id FROM orders
      WHERE payment = 'charging' AND asked_at < ?1 - 60000
      ORDER BY asked_at LIMIT 4`, [ctx.now]),
  };
}

// [handle] .ask_again
export function handle(ctx, db) {
  for (const order of ctx.prefetched.open) {
    db.execute("UPDATE orders SET asked_at = ?2 WHERE id = ?1",
      [order.id, ctx.now]).expectRows(1);
    worker.ask_bank(order.id, { charge: order.charge_id });
  }
  return "ok";
}
```

## Why each link is there

- **The message only names the charge.** Ignore the rest of it. A false one makes you ask, and the bank tells the truth.
- **The check for `charging`.** The same message twice changes nothing.
- **One action reads the answer.** The message and the cron both end there, so the rule is written once.
- **`asked_at`.** The one asked longest ago goes first, so one stuck payment can't hold up the rest.

If the bank doesn't answer, `bank_silent` runs and changes nothing. The order is still `charging`, and the cron asks again.

Don't use this for a service you can't ask. There, only its signature tells you who sent the message, and Kissly doesn't check signatures yet.

## Use it anywhere

| The message says | You ask |
|:---|:---|
| Paid | the bank for the charge |
| Delivered | the courier for the parcel |
| Signed | the signing service for the document |

[See the whole app](https://github.com/hireAlanAyala/kissly/tree/main/examples/recipes/ask-dont-trust)
