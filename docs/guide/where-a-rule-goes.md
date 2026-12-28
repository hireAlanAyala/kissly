# Where a rule goes

Your application has rules: stock is never below zero, an order is paid
by one charge, a cancelled order stays cancelled, only whoever placed an
order can see it. This page says where they go, with examples from a shop
([its source](https://github.com/hireAlanAyala/tiger_web/tree/main/examples/ecommerce-ts)).

**The handler decides. The database only says what a row can be.** Put a
rule in the handler unless it is one of three things the schema holds for
every handler at once: nothing twice (`UNIQUE`), what a row points to
exists (`REFERENCES`), and what one value may be (`CHECK (inventory >=
0)`).

You may be used to keeping rules in the database, because two requests
could change the same row between your check and your write. Here they
cannot: one change runs at a time, from reading its rows to saving its
writes, so what your handler checked is still true when it saves.

A rule over several rows is therefore the handler's as well
([two bookings may not overlap](#two-spans-of-time-that-may-not-overlap)).

| The rule is about | It goes | When it is broken |
|---|---|---|
| What a person may do, and when | The handler: a status of its own | The person is told why |
| What a handler expects of the rows it was given | An `assert` in the handler | The handler throws; nothing is saved |
| What one value may be, something that must be unique, or a row that must exist | The schema: `CHECK`, `UNIQUE`, `REFERENCES` | The database refuses the write; nothing of the request is saved |
| A value that depends on the current one | A relative write: `SET inventory = inventory - ?2` | |
| Two calls from one page that may cross | The design of the action: a relative write, the version the page saw, or one call at a time | |
| Time: what may follow what | The handler that decides the change, or rows that keep the history | |
| Who may see what | Your `prefetch` and `render`, with `ctx.visitor` and `ctx.user` | |

In every case, a handler still answers what a user can cause with a
status of its own ("Insufficient inventory"). The schema and the
assertions are for what only a bug can cause.

## What a row can be: the schema

State it in `schema.sql`, and name it, so that the message names it:

```sql
CREATE TABLE products (
    ...
    inventory INTEGER NOT NULL DEFAULT 0
        CONSTRAINT product_inventory_not_negative CHECK (inventory >= 0),
    ...
);

-- One charge pays one order.
CREATE UNIQUE INDEX order_charge_once ON orders (charge_id) WHERE charge_id != '';
```

The database then checks it on every write, whoever makes it: every
handler, the action a worker names, a cron, you in the `sqlite3` tool. A
`CHECK` says what one value may be: a range, or a list of allowed values
(`status IN ('pending', 'confirmed', 'failed', 'cancelled')`). When it may
go from one to another is the handler's to decide. `UNIQUE` and `PRIMARY
KEY` say what may exist once.

The shop still checks its stock itself and answers "Insufficient
inventory": a user asking for too much is not a bug. The constraint
catches the handler that forgot to check.

### What you see when one is broken

A handler's write that breaks a constraint is refused by the database.
Everything the action would have done is undone: all its writes (the
ones before the refused one too), the workers it asked for, and a sign
in or sign out. The user gets the failure page:

```
This could not be done

Nothing was changed. Trying again will not help.

Reference: 6d1c0e2a9b7f4c58a3e1d0f2b4c6e8a0
```

Under `tiger-web dev` the page also shows the record, with what the
database said, which write it was and its SQL:

```
action     .create_order
stage      execute_writes
cause      write_constraint (application)
applied    nothing
call took  under 10 ms
error      CHECK constraint failed: product_inventory_not_negative, in write 1: UPDATE products SET inventory = inventory - ?2, version = version + 1 WHERE id = ?1
```

`tiger-web failures <reference>` shows the same text, as
`failure text`. The values the write was given are not in it: they are
your users' data, and are in the record only with `--failures=inputs`
(`dev` keeps them). `tiger-web replay` runs your handler again and says
it answers as it did: the refusal came after your handler, in the
database. See [When something fails](failures.md).

The server goes on serving. When the action a worker named has a
write refused, the worker's failure action runs, with `ended:
"operation_failed"`; when the failure action's write is refused,
the dispatch ends there, recorded ([workers](workers.md)). A
cron's run that is refused counts as a failed run and waits longer
before the next ([crons](cron.md)).

### A row that must exist: `REFERENCES`

```sql
CREATE TABLE order_items (
    order_id TEXT NOT NULL REFERENCES orders (id),
    ...
);
```

The database refuses a line of an order that is not there, and the
deletion of an order that still has lines, as it refuses a broken
`CHECK`: `FOREIGN KEY constraint failed`. Say `ON DELETE CASCADE` where
the lines are to go with the order. As with the stock, a user's mistake
is still answered by the handler: read the product in `prefetch` and
answer "not found".

- **Index the child's column** (`CREATE INDEX order_items_order ON
  order_items (order_id)`). Deleting an order looks for its lines, and
  without an index reads the whole table.
- `DEFERRABLE INITIALLY DEFERRED` is refused by the build: write the
  parent's row before the child's.
- The `sqlite3` tool does not check foreign keys unless you tell it to
  (`PRAGMA foreign_keys = ON;`). The server checks every row there is
  when it starts, and refuses to start when one names nothing.
  With 3 million such rows it took 1.4 seconds, and about 3 after the
  machine itself was restarted.

## Changing the tables

`schema.sql` says what the tables are. `migrations/` says how a database
gets there. A change is written in both, and the build refuses the
project while they differ, so neither can be forgotten.

**A new column.** Write it in `schema.sql`, as the last column of its
table:

```sql
CREATE TABLE items (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  weight INTEGER NOT NULL DEFAULT 0
);
```

`tiger-web dev` says what is missing and goes on with the server it has:

```
error[schema_not_migrated]: schema.sql has what no migration makes
 --> schema.sql:4:3
  |
3 |   name TEXT NOT NULL,
4 |   weight INTEGER NOT NULL DEFAULT 0
  |   ^^^^^^ `items.weight` is in schema.sql, and no migration makes it
  ...
          -- migrations/0002_add_items_weight.sql
          ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;
```

Save those lines as that file. The server is built again and applies it:

```
tiger_web.db: applying migration 2 (0002_add_items_weight.sql)
tiger_web.db: migration 2 applied in 1 ms
```

Then use the column in your handlers, and commit both files. The build
has SQLite prepare the SQL of every handler on the tables `schema.sql`
makes, so a misspelt name, or a column that a migration dropped or renamed
and a handler still uses, is an error of the build at that place in the
handler, with the columns the table has.

The first start of the deployed server applies the migration to its
database and says so. Make a backup first ([backups](build-dev-deploy.md#backups)): a
build without the migration does not start on it any more.

**The rules of a migration.**

- Its name is four digits, `_`, a name and `.sql`. Numbers run from 0001
  with none missing. `0001_initial.sql` makes the first tables.
- It runs once per database. Never edit one that was applied anywhere
  that matters: write the next one. On your own machine, `tiger-web
  schema reset` deletes the database, and `dev` makes a new
  one.
- It is one transaction with its record: applied whole, or not at all.
  It holds no `BEGIN`, `COMMIT`, `ATTACH` or `PRAGMA`.
- When two are pending and the second fails, the first stays applied. If
  one may fail (a new constraint on rows you have not seen), ship it
  alone, and try it first on a backup restored into another folder.
- A row it inserts is written in `schema.sql` too, with every value as a
  literal.
- No column's `DEFAULT` is the current time or a random value
  (`CURRENT_TIMESTAMP`, `datetime('now')`, `random()`): the build refuses
  it. Give the column no default and its value in the INSERT, from
  `ctx.now` or `ctx.random` ([the clock and randomness in
  SQL](prefetch.md#the-clock-and-randomness-in-sql)).

**A constraint on a table that exists**, or a column removed, moved or
of another type. SQLite cannot change those in place: the table is made
again. In this order:

```sql
-- migrations/0003_items_named.sql
DROP VIEW item_names;

CREATE TABLE items_new (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL CHECK (name != ''),
  weight INTEGER NOT NULL DEFAULT 0
);
INSERT INTO items_new (id, name, weight) SELECT id, name, weight FROM items;
DROP TABLE items;
ALTER TABLE items_new RENAME TO items;

CREATE INDEX items_by_name ON items (name);
CREATE VIEW item_names AS SELECT name FROM items;
```

- **Rename the new table last.** Renaming the old one out of the way
  first makes every `REFERENCES items` of other tables follow it. The
  build finds that.
- **A view that reads the table is dropped first and made again after.**
  With the view there, SQLite refuses the rename.
- The table's indexes and triggers go with the old one: make them again.
- Rows of other tables that name this one are kept. Foreign keys are not
  checked while a migration runs, and all of them are before it is
  saved.
- **It needs disk: about twice the table's size**, until it ends.
- A row the new constraint refuses stops it, names the constraint, and
  changes nothing. Correct the rows with the `sqlite3` tool, or in the
  migration before the copy, and start again.

### When the server refuses a database

It says which of these it found, and what to do. In all but the last two
nothing was changed.

| The database | What to do |
|---|---|
| is newer than this server | Start the build that has the migration, or restore the backup made before it and start this one |
| had a migration that has changed since | Put the file back as it was, and write the change as a new one |
| had another migration under the number (two branches) | Keep the one that was applied, and give the other the next number |
| has tables and no record of migrations | It was not made by a server: check `--data` |
| has tables something else changed | Undo it, and write it as a migration |
| is in use, or locked | Stop the other server, or the program it names |
| does not take a setting (`journal_mode`): it is on a network drive | Take it to a folder on a disk of the machine: `tiger-web backup --data=<folder> shop.db`, then `tiger-web restore --data=<new folder> shop.db` |
| has a record that cannot be read, or is damaged | [Restore](build-dev-deploy.md#backups) your last backup |
| has rows whose foreign key names no row | Correct them with the `sqlite3` tool. After a migration that left some: that migration was undone |
| has rows a migration cannot take, or no disk for it | Correct them, or make room. That migration was undone |

## A rule about the rows a handler was given: `assert`

A handler decides from the rows its `prefetch` read. What it relies on
in them, and only a bug could break, is an assertion:

```ts
import { assert, worker } from "tigerweb-node";

// [handle] .create_order
export function handle(ctx: HandleContext, db: WriteDb): string {
  const items = lines_of(ctx.data.items);
  const products = ctx.prefetched.products as Array<any>;
  // `lines_of` makes one line per product, and an id is a product's key:
  // at most one row each.
  assert(products.length <= items.length);
  ...
}
```

A failed assertion throws. The request fails as any handler that throws
does: nothing saved, the failure page, and a record whose text names the
line, `[handle] .create_order: assertion failed
(at src/create_order.ts:84:3)`. Replay throws it again, with the
stack. Under `tiger-web dev` the server stops at it, so that it is not
missed, and starts again at the next save ([failures](failures.md)).

It cannot be caught away: a handler that catches a failed assertion and
goes on still fails with it. So does a worker, whose failure action then
runs with `"threw"`.

The condition is `true` or `false`. A length, a row or a promise is a
type error, and fails when the code runs too: write
`assert(rows.length > 0)`, `assert(order !== null)`.

There is no message to write, as in TigerBeetle, for the same reasons.
A failed assertion is read by whoever has the code: the line says what
was expected, and a string beside it can come to say something else. Why
it holds is a comment above it. To know which part failed, write two:
`assert(a); assert(b);`, not `assert(a && b);`.

What it can see: the rows as `prefetch` read them, before this
handler's writes. They are current, as one change runs at a time.

**Assert every rule that must always hold**, not only those you doubt. Most
will never fail, and that is the good outcome. Each one still does three
things:

- It says the rule, in the code, where the next person will change it.
- It stops a wrong save on the live site, whether or not a test thought of it.
- It gives `tiger-web check` something to notice. It cannot know that a
  refund above the price is wrong until you say so.

```ts
// A refund is never more than what was paid.
assert(refund_cents >= 0);
assert(refund_cents <= booking.paid_cents);
```

Write it in every action that relies on the rule, and once more where the row
is read next: before the write, assert the value you are about to save; in the
action that reads it later, assert it again. The second one finds a row that
another action spoiled.

Two things are not such a rule. What a person can cause
[gets a status](#what-a-user-can-cause-gets-a-status). And what is true now but
stops being true as time passes, "an offered room is free", fails for somebody
who did nothing wrong: assert it only where the action has just made sure.

An `assert` is not a test. It speaks only when a request gets there, so the
rule has a test as well.

What it cannot see: what its own writes do (`db.execute` runs after the
handler returns, and tells it nothing; the writes run in order, and the SQL
of each sees those before it), rows its `prefetch` did not
read, and anything after the save. A rule about the row a write leaves
behind is a `CHECK`.

What it says instead: how many rows each write changes. Only an
`INSERT` of one row with no conflict clause makes exactly one row or
fails (`VALUES (...)` or `DEFAULT VALUES`; `OR ABORT`, `OR FAIL` and
`OR ROLLBACK` fail too). Every other write can change none, or more
than one: an `UPDATE`, a `DELETE`, an upsert (`ON CONFLICT`, 1 when it
updates, 0 for `DO NOTHING`), `INSERT OR IGNORE` (0 when ignored),
`INSERT ... SELECT`, an `INSERT` of several rows, and a write that
begins with `WITH`. Each of those ends with `.expectRows(1)` (a whole
number written out, not a variable), or `.expectRows("any")` for one that may rightly change any
number; the build refuses one that does not (`write_rows_unstated`,
naming its form). The server compares SQLite's count of the rows the
statement changed, in the transaction: a difference fails the
action, nothing of it saved, and the failure's record names the
write, the count it said and the count it found.

SQLite does not count the rows a trigger changes, the rows a foreign
key's action (`ON DELETE CASCADE`) changes, or the rows `REPLACE`
deletes. `REPLACE`, `INSERT OR REPLACE` and `UPDATE OR REPLACE` are
refused for that (`write_replace`): write an upsert, which changes the
one row it names, and say its row,
`INSERT INTO stock (id, n) VALUES (?1, ?2) ON CONFLICT (id) DO UPDATE SET n = excluded.n`
with `.expectRows(1)`. A conflict clause in the schema
(`UNIQUE ON CONFLICT IGNORE` or `REPLACE`) changes what a plain
`INSERT` does the same way, and the build does not read the schema:
leave it out, and write the clause in the statement.

The SQL of a write, as of a query, is written out at the call: one
string in any quotes, or one template with no `${...}`, its values in
parameters (`?1`). A constant, strings joined with `+` or a template
with `${...}` is refused (`sql_not_literal`). The build reads it as
JavaScript does, escapes and line breaks included, and checks it: a
`prefetch` reads (`SELECT`, or `WITH ... SELECT`), a `handle` writes,
and neither names a table of the framework's.

### Two spans of time that may not overlap

Read one booking that is in the way, and answer with a status. Beside it,
read the bookings there are, and `assert` that no two of them overlap:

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

The status keeps the rule. The `assert` says what a double booking *is*,
which nothing else in the code does. Without it, `tiger-web check` sends its
[random requests](testing-check.md#requests-you-did-not-write), books a room twice
through an action where you forgot the rule, and finds nothing wrong. With
it, the next request for that room fails, and `check` shows you the two
bookings. Write it in every action that makes or moves a booking.

### What a user can cause gets a status

Not an assertion: that gives them the failure page, which says trying again
will not help.

Decide before you write. A status other than `"ok"` is a refusal, and a
refusal saves nothing: the build refuses a handle that can return one
after a `db.execute` or a `worker.` call
(`write_before_refusal`). When the writes are meant to stay (a failed
sign-in that counts the attempt), say so on that return, as the shop's
`verify_login_code` does: `return { status: "invalid_code", keep: true };`.

## A status, and the render that shows it

A status is a word of your own for what became of the action
(`"sold_out"`). Nothing declares it: the handle's returns are the list.
The build holds the render to that list, both ways: the render has a
branch for every status its handle returns (`render_status_missing`),
and tests for none its handle does not return
(`render_status_unreturned`), so a misspelled or a left-over branch
stops the build. So each `return` has its status written out. A function
that several handles share says what is wrong, and each handle returns it:

```ts
switch (problem(ctx.data.name)) {
  case "name_missing": return "name_missing";
  case "name_too_long": return "name_too_long";
}
```

What counts is a test of `ctx.status` itself, in the render function:

```ts
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html("<p>Ordered</p>", {}); return;
    case "sold_out": page.html("<p>Sold out</p>", {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

`if (ctx.status === "ok")` and `ctx.status === "ok" ? a : b` count as
well. These do not cover a status, because they do not say which one
they are for, or the build cannot see that it is the status they test:

| Written | Write instead |
|---|---|
| `const { status } = ctx; switch (status)` | `switch (ctx.status)` |
| `default:`, or a last `else` | a `case` for each status it stood for |
| `if (ctx.status !== "ok")` | `if (ctx.status === "sold_out")`, for each |
| `page.html(message(ctx), {})`, the test inside `message`, or in an arrow function | the test in the render, which gives `message` what it needs |

A handle that returns one status needs no test of it. A handle with no
function returns `"ok"`.

**A status is not an HTTP status.** Every page an action answers with is
sent as HTTP 200, whatever its status; `"not_found"` is not a 404. The
status is for your render, and for the logs. To tell the browser what
happened, write it on the page.

**`"ok"` after a dispatch means the work was accepted, not done.** When
the handle asked for a worker (`worker.charge_payment(...)`), `"ok"`
says that its writes and the request for the worker were saved together.
The worker has not run yet, and may fail. So the page says "Payment is
being taken", not "Paid"; the action the worker names records what came
of it ([workers](workers.md)).

## What a person typed: a message beside each field

Someone who types a name that is too long is told so, beside the name,
and keeps what they typed. So `route` does not judge it. `route` settles
the shape of the request, and returns `null` only for one that no page
of yours sends: no object, or no id where the page makes one. Its `null`
is answered "This could not be done", which helps nobody. What a person
typed is judged in `handle`.

One function says what is wrong, with a message for every field and `""`
for one that is fine. `handle` calls it to decide, and `render` calls it
again to say. This is the shop's, for a product (the constants are in
its `limits.ts`, with a reason beside each):

```ts
export function product_problems(product: any) {
  const problems = { name_error: name_problem(product.name), price_error: "" };
  if (!Number.isSafeInteger(product.price_cents) || product.price_cents < 0) {
    problems.price_error = "A price is a whole number of cents.";
  } else if (product.price_cents > price_cents_max) {
    problems.price_error = `A price is at most ${price(price_cents_max)}.`;
  }
  return problems;
}

export function any_problem(problems: Record<string, string>): boolean {
  return Object.values(problems).some((message) => message !== "");
}
```

The action, `create_product`. An edit of a product uses the same
function, so the two cannot come to differ:

```ts
// [route] .create_product
// match POST /products
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  const id = String(parsed.id || "");
  if (!/^[0-9a-f]{32}$/.test(id)) return null;
  return { id, data: { id, name: parsed.name, price_cents: parsed.price_cents } };
}

// [prefetch] .create_product
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { existing: db.query("SELECT id FROM products WHERE id = ?1", [ctx.id]) };
}

// [handle] .create_product
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (any_problem(product_problems(ctx.data))) return "invalid";
  if (ctx.prefetched.existing) return "version_conflict";
  db.execute("INSERT INTO products (id, name, price_cents) VALUES (?1, ?2, ?3)",
    [ctx.id, ctx.data.name, ctx.data.price_cents]);
  return "ok";
}

// [render] .create_product
export function render(ctx: RenderContext, page: Page): void {
  const problems = product_problems(ctx.data);
  switch (ctx.status) {
    case "ok":
      page.sig({ ...problems, name: "", price: "", message: "Product added." });
      return;
    case "invalid":
      page.sig({ ...problems, message: "" });
      return;
    case "version_conflict":
      page.sig({ ...problems, message: "Product already exists" });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

And the page, with a signal for each field and one for its message:

```html
<script type="kissly">
sig name = "";
sig name_error = "";
sig price = "";
sig price_error = "";
sig message = "";
async function add() {
  const price_cents = price.trim() === "" ? null : Number(price);
  await action.create_product(null, { id: genId(), name, price_cents });
}
</script>
<form onsubmit="add()">
  <label for="name">Name</label>
  <input id="name" value="{{name}}" oninput="name = this.value">
  <p role="alert">{{name_error}}</p>
  <label for="price">Price, in cents</label>
  <input id="price" value="{{price}}" oninput="price = this.value">
  <p role="alert">{{price_error}}</p>
  <button>Add</button>
</form>
<p role="status">{{message}}</p>
```

- **Every answer sets every message**, on `"ok"` too. That is what takes
  away the message of a field that has been put right.
- **What was typed stays**, because the answer sets no signal that holds
  it. Only `"ok"` empties the form.
- **An empty field is not 0.** `Number("")` is, so the page sends `null`,
  and the function refuses it.
- **A field that was not sent is `undefined` in `handle`**, and one that
  was not a number (`NaN`) is `null`: neither fails the request, so the
  function that judges the field answers for both.
- **`prefetch` runs before `handle`**, with whatever was typed. Where a
  query takes a typed value, as the shop's sign-in takes an email, make
  it a string in `route` (`String(parsed.email || "")`): any text is a
  value a query can take, and an object is not.
- **A text over the project's `body_max` reaches no handler.** The page
  shows the framework's notice, which names the limit
  ([a request that is too large](failures.md#a-request-that-is-too-large)).
- **A request that no page's script made** (`ctx.call` is `null`)
  cannot carry a signal. If the action is to answer one, write the
  messages as markup, as the shop's `answer.ts` does.

Under `tiger-web dev`, a request whose route returned `null` is
answered with the action's name: "create_product: its route returned
null: the page sent the wrong shape, or a rule about typed input belongs
in the handle."

## A write that depends on the current value: write it relative

Write the change, not the result you computed:

```ts
// The shop's transfer_inventory.ts
db.execute(
  "UPDATE products SET inventory = inventory - ?2, version = version + 1 WHERE id = ?1",
  [ctx.id, qty],
).expectRows(1);
```

rather than `SET inventory = ?2` with `source.inventory - qty`. Both give
the same result today. Written relative, the write is right on its own.

A value the user sets is the exception. The shop's `update_product`
writes the price and stock the user typed, as they typed them: that is
the point of an edit. It refuses an edit made on an older page by its
version (`version_conflict`).

## An id that the page chose

`genId()` makes a new id, but a request can be written by hand, and then
the id is whatever its sender wants: one of another row, or one they used
before for something else.

- **It may be somebody else's row.** An action that makes a row looks for
  one with that id first, and answers with a status when it is not the
  asker's.
- **It is the id of one row, in one table.** Where the same action also
  writes a second row (a mail beside the booking), give that row an id
  of its own, `ctx.random.id("mail")`. With the page's id used for both,
  somebody who sends an id that is already in the second table gets a
  first row that later actions cannot finish: each tries to write the
  second one, the database refuses it as a duplicate, and nothing is
  saved.

### Sent twice, and two rows

A button is pressed twice, or a person sends again because no answer came.
An action that makes its row under `ctx.random.id(...)` then makes two, both
answered `ok`: two closures of one room, and opening one leaves the other.
So does a page that calls `genId()` in the call itself, at each press.

**Make the id once for each form, in the page, and look for it in the
action.**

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

Every press until the answer sends the same id. When no answer comes the
line after `await` is not reached, so the next press sends it again, and
that is safe: the guest is added once, whether or not the first one arrived.

Where two alike make no sense whoever sends them, say that too: a `UNIQUE`,
or a query for one that is there already (a closure of this room over these
days) and a status.

## Two calls from one page that may cross

A page sends a call when it is made, and does not wait for the one
before it: two writes from quick clicks may reach the server in either
order. The framework does not reorder them. An action is designed so
that the order does not matter, or so that the late one is refused.

The case that goes wrong is a call that sends a result: "set the
quantity to 3" from a page that showed 2, then "set it to 4". If the
first arrives last, the cart says 3. No ordering by the framework makes
a result computed on an old page right. Three designs make it
impossible.

**Send the change, not the result.** "One more" and "one fewer" give
the same total in either order, and the write is the relative one
above, as in the shop's `transfer_inventory`:

```sql
UPDATE products SET inventory = inventory - ?2, version = version + 1 WHERE id = ?1
```

**Send what the page saw.** Where the user sets a value (a typed
number, an edited price), the call carries the version of the row the
page showed, and the handler refuses a call made on an older one. The
shop's `update_product` does this and answers `version_conflict`. The
late call is refused out loud, not applied over the newer one.

**Send one at a time.** A signal says a call is in flight, and the
control waits for it. This is the page's own code:

```html
<script type="kissly">
sig state = "idle";
async function save() {
  state = "saving";
  try {
    await action.add_note(genId(), { text });
  } finally {
    state = "idle";
  }
}
</script>
<button disabled="{{state === 'saving'}}">Save</button>
```

The `finally` ends the wait when the call fails too
([when a call fails](after-a-write.md#when-a-call-fails)).

It holds for one tab. Another tab, or another device, is another page:
only the first two designs hold across them.

When an older save must not replace a newer one, see
[action order](action-order.md).

## A rule over time

A rule about what may follow what ("an order is cancelled only while
pending, and before it is charged", "a paid order is never marked
unknown") is held one of two ways.

**Where the change is decided.** The handler that makes the change
checks the row it read, and answers each case in its own words. From
the shop's `cancel_order`:

```ts
if (order.status !== "pending") return "order_not_pending";
if (order.payment_status === "paid") return "order_paid";
if (order.payment_status === "charging") return "payment_charging";
if (order.payment_status === "unknown") return "payment_unknown";
```

Think of the states that are not settled yet, too: an order that is
`charging` may be paid a moment later, so it cannot be cancelled either.
An action a worker names may come late, and checks in the same way:
`payment_failed` marks only an order still `charging`, so a late failure
never overwrites `paid`.

How two columns of a row go together can be a `CHECK` as well ("a
confirmed order is paid"), when every row there is keeps it. Rows made
before the rule may not: the migration that adds the `CHECK` then stops,
and the server does not start on that database. Correct those rows in
the migration if there is a true value to give them. The shop has none
to give an order that was confirmed and never paid, so it leaves the
`CHECK` out, and its `schema.sql` says so.

**By keeping the history as rows.** Then the rule is about rows that
exist now, and the schema can hold it. An order's lines keep the price
each product had when it was ordered, so "an order is charged what its
products cost then" is a rule about the lines, not about the past:

```sql
CREATE TABLE order_items (
    ...
    price_cents INTEGER NOT NULL,
    line_total_cents INTEGER NOT NULL,
    CONSTRAINT item_line_total CHECK (line_total_cents = quantity * price_cents)
);
```

**A rule about the time now** is held in the handler, with `ctx.now`.
The schema cannot: SQLite fails a write whose `CHECK` asks for the time.

## Who may see what

That is your application's check, in `prefetch` and `render`. The
framework tells you who is asking: `ctx.visitor` (this browser) and
`ctx.user` (who is signed in on it, or `null`). The shop shows an order
only to whoever placed it, by asking only for theirs:

```ts
// [prefetch] .get_order
order: db.query(
  "SELECT ... FROM orders WHERE id = ?1 AND (visitor = ?2 OR user_id = ?3)",
  [ctx.id, ctx.visitor, ctx.user],
),
```

Anyone else gets "Order not found", as for an order that does not
exist. A live page is rendered again for the visitor that opened it, so
the same rule holds there. See [sessions](sessions.md).

## What the framework does not do

- **No rule language.** Rules are SQL constraints and your own code.
- **No checks after a save, and no checks that read whole tables on
  every save.** A rule across many rows ("an order's total is the sum
  of its lines") is held by how it is written: the handler that writes
  both, from the same values, and constraints on each row.
- **No triggers.** A trigger makes a write do more than its SQL says:
  someone reading the handler, its record or its replay does not see
  it. Explicit checks are preferred. The example uses none, and this
  guide recommends none.
- **No undoing of a migration.** The way back is the copy made before
  it, or a new migration.
