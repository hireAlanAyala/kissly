# Rules: where is this one kept?

**The handler decides. The database only says what a row can be.** One action
at a time runs between reading its rows and saving its writes. So what your
handler checked is still true when it saves, over many rows too.

| The rule is about | It goes | When it is broken |
|---|---|---|
| What a person may do, and when | `handle`: a status of its own | The person is told why |
| What must always hold in the rows | An `assert` in `handle` | Nothing is saved, and you have a record |
| One value, something unique, a row that must exist | `schema.sql`: `CHECK`, `UNIQUE`, `REFERENCES` | The same |
| Who may see or do what | `prefetch` and `handle`: [sessions](sessions.md#what-a-user-may-do-staff-and-customers) | The person is told, or sees nothing |

What a person can cause always has a status, also where the schema holds the
rule: the other two show the failure page, which helps nobody. Write no
trigger: whoever reads the handler does not see what it does.

## In the schema

```sql
CREATE TABLE products (
    ...
    inventory INTEGER NOT NULL DEFAULT 0
        CONSTRAINT product_inventory_not_negative CHECK (inventory >= 0)
);

-- One charge pays one order.
CREATE UNIQUE INDEX order_charge_once ON orders (charge_id) WHERE charge_id != '';
```

- Name the constraint: the failure's record then says which one broke.
- A `CHECK` is about one row: a range, a list of values, two columns that go
  together. It may not ask for the time.
- **`REFERENCES orders (id)`**: a line of an order that is not there is refused,
  and so is deleting an order that has lines, unless you say
  `ON DELETE CASCADE`. Index the column, or each delete reads the whole table.
  Write the parent's row first.
- Write no `ON CONFLICT` in a table: it changes what a plain `INSERT` does, and
  nothing says so. It belongs in the statement.

A table that exists gets a new rule by a migration:
[changing a live site](changing-a-live-site.md).

## `assert`: what must always hold

```ts
import { assert } from "kissly";

// A refund is never more than what was paid.
assert(refund_cents >= 0);
assert(refund_cents <= booking.paid_cents);
```

**Assert every rule that must always hold**, not only those you doubt. Most
never fail. Each still says the rule where the next person will change it,
stops a wrong save on the live site, and gives `kissly check` something to
notice.

- Twice: before the write, on the value you save, and in the action that reads
  the row next.
- One condition in each, and `true` or `false`: `rows.length > 0`, not
  `rows.length`. The reason is a comment above. There is no message to write.
- It sees the rows as `prefetch` read them, not what your writes leave.
- Not for what stops being true as time passes ("an offered room is free"),
  unless this action has just made sure.
- It cannot be caught. Under `kissly dev` it stops the server, so that you
  see it; on a live site only the request fails.
- It is no test: it speaks only when a request gets there.

### Two spans of time that may not overlap

The status keeps the rule. The `assert` says what a double booking is, so that
`check` finds the action where you forgot it:

```ts
// [prefetch] .book_room
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    clash: db.query("SELECT id FROM bookings WHERE room_id = ?1 AND starts_at < ?3 AND ends_at > ?2 LIMIT 1",
      [ctx.data.room_id, ctx.data.starts_at, ctx.data.ends_at]),
    booked: db.queryAll("SELECT starts_at, ends_at FROM bookings WHERE room_id = ?1 AND ends_at > ?2 ORDER BY starts_at LIMIT 100",
      [ctx.data.room_id, ctx.now]),
    same: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .book_room
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { clash, booked, same } = ctx.prefetched;
  // No two bookings of a room overlap.
  for (let i = 1; i < booked.length; i++) assert(booked[i - 1].ends_at <= booked[i].starts_at);
  if (ctx.data.starts_at >= ctx.data.ends_at) return "invalid";
  if (same) return "done_before";
  if (clash) return "taken";
  db.execute("INSERT INTO bookings (id, room_id, starts_at, ends_at) VALUES (?1, ?2, ?3, ?4)",
    [ctx.id, ctx.data.room_id, ctx.data.starts_at, ctx.data.ends_at]);
  return "ok";
}
```

## Sent twice

A button is pressed twice, or again because no answer came. So **the page makes
the id, once for each form, and the action looks for it**:

```html
<script type="kissly">
sig name = "";
let id = genId();
async function add() {
  await action.add_guest(id, { name });
  id = genId();
}
</script>
```

```ts
if (ctx.prefetched.existing) return "ok";   // SELECT id FROM guests WHERE id = ?1
```

Every press until the answer sends the same id, and the guest is added once.
With `genId()` in the call, or `ctx.random.id(...)` in the action, there are two.

A request can be written by hand, so the id may be anybody's:

- It may be somebody else's row. Answer with a status when the row is not the
  asker's.
- Use it for one row of one table. A second row gets `ctx.random.id("mail")`.

Where two alike make no sense whoever sends them, add a `UNIQUE`, or a query and
a status.

### The browser may send it again by itself

When the server, or a proxy in front of it, dies before it answers a save, the
browser may send the same save again. Nobody pressed anything, and the page is
not told. We saw Firefox send one save 10 times, and Chromium 7. Each can be
one more order. A disabled button does not stop it.

The page's id does: it is the same every time. Look for the order before
anything else, and answer with the one there is:

```ts
// [handle] .place_order
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { order, product } = ctx.prefetched;   // order: by ctx.id
  if (order) return order.visitor === ctx.visitor ? "ok" : "not_yours";
```

The stock and the `INSERT` come after. `"ok"` shows "Your order is placed." each
time, and there is one order. `id` is the table's `PRIMARY KEY`: a second row is
refused even if the handler forgets.

"One more" with no row of its own is counted again. Give it a row, too.

## Two saves that cross

Two quick clicks may arrive in either order, and a page may be an hour old. Pick
the first that fits:

1. **Send the change, not the result.** "One more" comes out right in any order:
   `UPDATE products SET inventory = inventory - ?2 WHERE id = ?1`.
2. **Send what the page saw**, where a person sets a value: a price, or a
   `version` column. Refuse the save when the row has moved on.
3. **Send one at a time.** Disable the button until the answer. It holds for one
   tab only, and [a call that fails](after-a-write.md#when-a-call-fails) must end it.

To drop the older of two saves from one page: [action order](action-order.md).

## What may follow what

The handler that makes the change checks the row, and answers each state in
words:

```ts
if (order.status !== "pending") return "order_not_pending";
if (order.payment_status === "paid") return "order_paid";
if (order.payment_status === "charging") return "payment_charging";
if (order.payment_status === "unknown") return "payment_unknown";
```

- Think of the states that are not settled: an order being charged may be paid
  a moment later.
- An action a worker names may come late. It changes only a row still in the
  state it left.
- **What was agreed is a fact: store it.** An order's line keeps the price of
  that day.
- What follows from other rows is not stored. If a total must be, one handler
  writes both from the same values.
- A rule about the time now is the handler's, with [`ctx.now`](time.md).

**Every value of a state gets its own line.** Where code decides by a column whose
`CHECK` lists its values, write one branch for each value and let the end fail. An
`else` decides for the values you did not think of, and for the one added next
year. Only a function of its own may
[`throw`](actions.md#none-of-them-passes-an-error-up).

```ts
// Not this: a refused refund is told as on its way.
refund.state === "done" ? "was paid back." : "is being paid back."

switch (refund.state) {
  case "due":
  case "sending": return "is being paid back to your card.";
  case "unknown": return "may have been paid back. We are asking.";
  case "refused": return "was refused by the card company. We still owe it.";
  case "done":    return "was paid back to your card.";
}
throw new Error("refund state " + refund.state);
```

- A row that `WHERE state = 'taken'` did not find is an `else` too. Read the state
  and branch on it before you say "nothing".
- A list in SQL cannot fail at its end. When a `CHECK` gains a value, read every
  query that names a value of that column.
