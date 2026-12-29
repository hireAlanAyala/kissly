# Keep old promises

**Sometimes a rule changes after people have agreed to it.** Ann books in January: cancel in the last 24 hours and you get half back. In February you change it: in the last 72 hours, nothing. Ann still gets half.

**So: save the terms in the row, and let the row decide.**

```sql
ALTER TABLE bookings
ADD COLUMN terms INTEGER NOT NULL DEFAULT 1;
```

```ts
export const TERMS_TODAY = 2;

function late(booking) {
  const half = Math.floor(booking.paid_cents / 2);
  switch (booking.terms) {
    case 1: return { hours: 24, back: half }; // January
    case 2: return { hours: 72, back: 0 }; // February
    default: throw new Error(`no terms ${booking.terms}`);
  }
}

export function refund(booking, now) {
  const { hours, back } = late(booking);
  const left = booking.starts_at - now;
  return left < hours * HOUR ? back : booking.paid_cents;
}
```

Cancelling asks it:

```ts
const back = refund(booking, ctx.now);
```

Booking saves `TERMS_TODAY` in the row:

```ts
[ctx.id, starts_at, PRICE, TERMS_TODAY]).expectRows(1);
```

## Cancelling, whole

```ts
// [route] .cancel_booking
// match POST /bookings/:id/cancel
export function route(req) {
  return { id: req.params.id };
}

// [prefetch] .cancel_booking
export function prefetch(ctx, db) {
  return {
    booking: db.query(`SELECT starts_at, paid_cents,
      refund_cents, terms FROM bookings
      WHERE id = ?1`, [ctx.id]),
  };
}

// [handle] .cancel_booking
export function handle(ctx, db) {
  const { booking } = ctx.prefetched;
  if (!booking) return "closed";
  if (booking.starts_at <= ctx.now) return "closed";
  if (booking.refund_cents !== null) return "closed";
  const back = refund(booking, ctx.now);
  db.execute(`UPDATE bookings SET refund_cents = ?2
    WHERE id = ?1`, [ctx.id, back]).expectRows(1);
  return "ok";
}

// [render] .cancel_booking
export function render(ctx, page) {
  const { booking } = ctx.prefetched;
  switch (ctx.status) {
    case "ok": {
      const back = refund(booking, ctx.now);
      page.html(`<div id="booking">
        Cancelled. You get ${dollars(back)} back.</div>`, {});
      return;
    }
    case "closed":
      page.html(`<div id="booking">
        This can't be cancelled any more.</div>`, {});
      return;
  }
}
```

## Why each part is there

- **The default is 1, today is 2.** The default is for old rows. A new row that names no terms gets the old ones, and no error.
- **`promise` asks `late` too.** It writes the sentence on Ann's page, so what she reads is what you pay.
- **`default` throws.** Never guess what a row was promised.
- **The page sends the terms it showed.** If they have changed, booking refuses.

## Test both terms

Today's, through the whole app:

```test
test: in the last 72 hours, nothing comes back

at 2026-02-20 09:00
ann POST /bookings/$b {"starts": "2026-03-01", "terms": 2}
    -> book ok
at 2026-02-26 12:00
ann POST /bookings/$b/cancel
    -> cancel_booking ok
    shows "You get $0.00 back."
```

A `.test` can't make a booking from before the change. It can [begin from one you kept](https://github.com/hireAlanAyala/kissly/blob/main/docs/guide/testing-kept-rows.md). Test the old terms in TypeScript too:

```ts
test("January: half back, in the last 24 hours only", () => {
  const hour = 60 * 60 * 1000;
  const starts_at = Date.parse("2026-03-01");
  const ann = { starts_at, paid_cents: 8000, terms: 1 };
  assert.equal(refund(ann, starts_at - 12 * hour), 4000);
  assert.equal(refund(ann, starts_at - 48 * hour), 8000);
});
```

## When the old terms can go

Delete `case 1` when this says 0:

```
SELECT count(*) FROM bookings
WHERE terms = 1 AND refund_cents IS NULL
AND starts_at > unixepoch() * 1000
```

## When not to use it

**Do you know the answer when the row is saved?**

- **Yes:** save the answer. A price is copied to the booking.
- **No:** save the terms. What Ann gets back depends on when she cancels.

A corrected mistake is owed to everyone. Change every `case`.

## Use it anywhere

| The rule | Its terms are in |
|:---|:---|
| Late fee | the loan |
| Warranty | the sale |
| Plan | the subscription |

[See the whole app](https://github.com/hireAlanAyala/kissly/tree/main/examples/recipes/keep-old-promises)
