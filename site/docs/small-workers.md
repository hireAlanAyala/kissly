# Small workers

**A worker carries. An action decides.**

An action can't wait. A worker can. Use one to charge a card, send an email or call an AI.

## Three parts

**Ask.** Save what you know, then start the worker.

```ts
// [handle] .create_order
db.execute(`INSERT INTO orders (id, total, payment)
  VALUES (?1, ?2, 'charging')`, [ctx.id, total]).expectRows(1);
worker.charge_payment(ctx.id, { amount: total, key: ctx.id });
return "ok";
```

**Carry.** Make the call and hand on the answer, whatever it is.

```ts
// [worker] .charge_payment
// timeout 30s
// failed .payment_unknown
export async function charge_payment(ctx) {
  const answer = await bank.charge(ctx.data.amount, { key: ctx.data.key });
  action.payment_answered(ctx.id, answer);
}
```

**Decide.** Read the answer in an action, where your tests can reach it.

```ts
// [handle] .payment_answered
if (ctx.data.status === "succeeded") return paid(ctx, db);
if (ctx.data.status === "declined") return declined(ctx, db);
return unknown(ctx, db);
```

## Keep the worker small

Your tests run your actions. They don't run your workers. An `if` in a worker is a rule nobody checks.

## When no answer comes

The worker threw, or ran out of time. Kissly runs `payment_unknown`.

**Unknown isn't declined.** The card may have been charged. To try again, send the same key.
