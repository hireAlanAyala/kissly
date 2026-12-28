# Prefetch: saying what to read

A request passes through four functions you write, in this order:

| | |
|---|---|
| `route` | Says which action the request is, and its id and data |
| `prefetch` | Says what the action needs from the database |
| `handle` | Decides, from those rows: writes, asks for workers, returns a status |
| `render` | Makes the response |

The server runs the steps between them. `prefetch` does not read the
database: it **declares** queries, and the server runs them. The rows
are there when `handle` and `render` run, under the names `prefetch`
gave them.

All four are plain functions, not `async`: each is called and its
answer taken the moment it returns. A promise is not an answer, and
what an `async` handle did after its first `await` would happen after
the request was answered, its writes lost. So the build refuses an
`async` route, prefetch, handle or render, and one that returns a
promise anyway fails its request. Work that waits, such as a call to
another service, belongs in a [worker](workers.md).

They are deterministic too: run again on the same action (a live
page rendered again, a test), each gives the same answer. So the build
refuses, in their bodies, what reads or waits on the world outside what
they were given, and says what to use instead:

| Refused | Use instead |
|---|---|
| `Date.now()`, `new Date()` (no argument), `Date()`, `performance.now()` | `ctx.now`, the action's time (`req.now` in route); `new Date(ctx.now)` is allowed |
| `Math.random()`, `crypto.randomUUID()`, `crypto.getRandomValues()` | `ctx.random` (`req.random` in route) |
| `fetch(...)` | a [worker](workers.md) |
| `await`, `.then(...)`, `new Promise`, `setTimeout`, `setInterval`, `setImmediate`, `queueMicrotask` | a [worker](workers.md) |

```
error[clock_read]: a handler reads the machine's clock
  --> src/get_order.ts:14:19
   |
13 |       const order = ctx.prefetched.order;
14 |       const age = Date.now() - order.created_at;
   |                   ^^^^^^^^^^ `Date.now()` reads the clock
   |
   = in: [render] .get_order
   = why: a handler run again on the same action (a live page, a replay, a test) must give the same answer
   = help: use the action's time: `req.now` in a [route], `ctx.now` in a [prefetch], [handle] or [render]
```

Every error the build can give, with an example, is in
[What the build says when it refuses a project](build-errors.md).

SQL is held to the same: see [the clock and randomness in
SQL](#the-clock-and-randomness-in-sql).

The build reads code: the words in a comment, a string or a
template's text are not refused, and a template's `${...}` parts are
code. A method of something else (`order.fetch(...)`) is not the
global. The build does not read the body of a helper your function
calls.

The sidecar enforces the same rule when the code runs, helpers
included. While it calls route, prefetch, handle or render, the clock,
randomness, `fetch` and the timers above are not there: whatever
reaches one, your function or a helper it calls in any file, throws at
that line, and the request fails as if your function had thrown:

```
[handle] .create_order: uses `Date.now()`, which reads the machine's
clock: use `ctx.now`, the action's time (at src/util.ts:4:10)
```

`node:crypto`'s `randomBytes`, `randomInt`, `randomUUID`,
`randomFillSync` and `getRandomValues`, and `process.hrtime()`, are
refused the same way. Catching the error does not help: the request
still fails. `new Date(ctx.now)`, `Date.parse`, `instanceof Date` and
`console.log` work as usual.

Not caught, by the build or the sidecar: state kept at the top of a
module (a counter, a cache), reading files or `process.env`, and other
ways to the time (`Intl.DateTimeFormat().format()` with no date,
`process.uptime()`). Each breaks the same rule without an error; keep
them out of handlers. A worker is exempt: it is where the outside is
reached.

So a setting that a handler needs (an opening hour, a fee) is a constant
in a file your handlers import, or a row, when it changes without a
deployment. The address and the key of a service are the worker's, which
reads them from `process.env`.

The id `route` returns is 32 lowercase hex digits (dashes are allowed
and removed), or none at all (`id` left out, or null): then
`ctx.id` is `null` in every phase, and a query given it finds no row, as
with any `NULL`. In TypeScript it is `string | null`: a function
of yours that is given `ctx.id` takes both. `worker.<name>`,
`action.<name>` and `value` do, and throw when it is null. 32 zeros are no id. Anything
else, such as a client's id that is too short or in capitals, is not
read as some other id: the route does not match, and the request is
answered as one no route matches. A path's `:id` is held to the same
rule before your `route` runs. `render` writes its page on `page` and
returns nothing; a value it returns fails the request.

```ts
// [prefetch] .transfer_inventory
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    source: db.query("SELECT id, inventory FROM products WHERE id = ?1", [ctx.id]),
    target: db.query("SELECT id, inventory FROM products WHERE id = ?1", [ctx.data.target_id]),
  };
}

// [handle] .transfer_inventory
export function handle(ctx: HandleContext, db: WriteDb): string {
  const source = ctx.prefetched.source;   // a row, or null
  const target = ctx.prefetched.target;
  if (!source || !target) return "not_found";
  ...
}
```

`db.query` declares a query for one row (or null). `db.queryAll`
declares one for an array of rows. Neither returns rows.

A `db.query` that finds a second row fails the request: your `handle`
does not run, nothing is changed, and the failure's record says which
query it was, by the name your prefetch gave it, and its SQL:

```
[prefetch] .create_collection: "existing", a query for one row, found a second (read a list with queryAll): SELECT id FROM collections WHERE name = ?1
```

One row where there are several is a wrong answer that looks right. Ask
by something unique (the primary key, a `UNIQUE` column); when any one
of several will do, say which: `ORDER BY created_at DESC LIMIT 1`. The
same holds in a cron's prefetch, whose run fails and is tried again
later, and on a live page, which keeps the page it showed and is tried
again later.

A row has the columns its SQL returned, and `ctx.prefetched` the names
your prefetch returned. Reading any other name throws where you read it,
in `handle` and in `render`, and the request fails:

```
[handle] .cancel_order: the row of "order" has no column "statsu"; it has id, status
[handle] .cancel_order: ctx.prefetched has no query "ordr"; it has order
```

A column that is there and empty is `null`, never missing, so
`if (order.paid_at)` is fine. In a function that is given rows of
several queries, ask with `in`: `"paid_at" in row ? row.paid_at : null`
(`row.paid_at ?? null` reads it, and throws). In all else a row is an
ordinary object: log it, spread it, `JSON.stringify` it. A copy
(`{ ...row }`) no longer refuses.

## Rules

- **Its parameters are named `ctx` and `db`**, used or not.
- **One query cannot use another's rows**: none has run when `prefetch`
  returns. If the second read depends on the
  first, write it as one SQL statement (a join, a subquery, `IN`).
- **Return every query, by name, in the order you make them.** A query
  may be held in a name first:

  ```ts
  const order = db.query("SELECT ... WHERE id = ?1", [ctx.id]);
  return { order };
  ```

- **One `return`, of an object written out.** Not an object built up
  key by key, not a spread, and nothing in it that is not a query. An
  arrow that is the object it returns is the same thing, without the
  `return`:

  ```ts
  export const prefetch = (ctx: PrefetchContext, db: PrefetchDb) => ({
    order: db.query("SELECT ... WHERE id = ?1", [ctx.id]),
  });
  ```

  End such an arrow with `;`, as above. The build reads its body up to
  that `;`, and refuses an arrow written without one: it cannot tell
  where the function stops. This holds for an arrow under any
  annotation, not only a prefetch's.

- **The same queries on every request.** Parameters may differ; which
  queries there are may not. No query inside an `if` or a loop. For a
  list of ids, pass them to one `IN (?1, ?2, ...)`.
- **`SELECT` only.** Writes belong to `handle`.
- **At most 16 queries.**

Nothing to read is `return {};`.

## What you see when a rule is broken

The build refuses what it can read from the source, and says what to write
instead.

The database is yours only in the function it is given to: in a prefetch
and a handle, the second parameter is named `db`, and all you do with it
is call it there. The build checks the SQL of each such call, and in a
function given `db` it would see none, so that is refused
(`db_not_called`). A function of your own makes values; the prefetch or
the handle holds the SQL:

```ts
// [prefetch] .get_order
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT id, note FROM orders WHERE id = ?1", [order_id(ctx)]) };
}
```

What it cannot read (a function that returns a promise, a query made on
some requests and not others) is refused when it runs: the request
fails, and the reason is in the server's log. The client gets the
framework's failure page, which says only that nothing was changed and
that trying again will not help: the same request fails the same way.
The log line:
`sidecar failed: .<action> (...): [prefetch] .<action>: ...`.

## A value a query or a write is given

A parameter is `null`, a number, a string, a boolean, a bigint or a
`Uint8Array`. `null` is SQL's NULL. Anything else is refused where you
give it, in a `prefetch`, a `handle` and a worker alike: the action
fails, nothing of it is saved, and the server's log and the failure's
record name the value, the SQL and your line:

```
[handle] .create_product: db.execute: ?2 is undefined, as a misspelt name is; write null if empty is meant. The SQL: INSERT INTO products (id, price_cents) VALUES (?1, ?2)
```

`undefined` is what `ctx.data.pirce` reads as. It is never stored as
NULL for you. A field a client may leave out is one you name: give it a
value in `route` (`note: parsed.note ?? null`), or where you use it
(`ctx.data.note ?? null`). `NaN` is refused too: SQLite has none, and
would store NULL. `Infinity` is a number SQLite keeps.

### Whole numbers past 9007199254740991

SQLite's integers go to 9223372036854775807. A JavaScript number holds a
whole number exactly only up to 9007199254740991
(`Number.MAX_SAFE_INTEGER`), either side of zero, and rounds past it. The
SDK never gives you a rounded one: a row that holds such an integer
fails the action, or the worker's query, before your code sees it:

```
[prefetch] .get_account: the row of "account" has 9007199254740993 in column "balance": a JavaScript number holds a whole number exactly only up to 9007199254740991 (Number.MAX_SAFE_INTEGER), either side of zero. Read it as text, CAST(... AS TEXT) AS "balance" in the SELECT; BigInt(...) of that text is the number, and SQL takes it back
```

Read it as text, count with a bigint, and give the bigint back:

```ts
// In the prefetch.
db.query("SELECT CAST(balance AS TEXT) AS balance FROM accounts WHERE id = ?1", [ctx.id])

// In the handle.
const balance = BigInt(ctx.prefetched.account.balance) + 1n;
db.execute("UPDATE accounts SET balance = ?2 WHERE id = ?1", [ctx.id, balance]).expectRows(1);
```

A bigint is stored as the integer it is. So is the text in a column
declared `INTEGER`; in a column of no type it stays text, so there give
the bigint.

A number past that limit is refused as a parameter too, from
9007199254740992 to 2^63: it may have been rounded before SQL was given
it, as `9007199254740993` is as soon as it is written. This holds for a
`REAL` column as well: give `BigInt(value)`, and SQLite stores the same
number. Past 2^63 SQLite has no integer, and a number is stored as a
`REAL`.

## One round trip or two

A query's SQL is written out where it is run: the first argument of
`db.query` and `db.queryAll` is one string, or one template with no
`${...}`. A constant, strings joined with `+` or a template with
`${...}` are refused by the build (`sql_not_literal`); a value goes in
a parameter (`?1`).

A `db.queryAll` ends with a `LIMIT` whose number is written out, here and
in a worker, or the build refuses it (`query_all_without_limit`,
`query_all_limit_not_number`). A list that is short for another reason
says so too: the lines of an order that holds at most ten end with
`LIMIT 10`, and so does a `json_each` of at most ten ids. A row past the
number is not read, and nothing says so: where there may be more, ask for
one more than is shown ([pagination](pagination.md)). An action that acts
on every row asks for one more than it takes, and returns a status or
fails an `assert` when that one comes; or it writes one `UPDATE ... WHERE`
with `.expectRows("any")`, which needs no list. A count is one row,
`db.query`. Without an `ORDER BY` the rows may come in any order, and in
another one tomorrow.

The parameters are the second argument, one list written in the call,
`?1` its first value. It is always given, `[]` when the query takes
none, and a list made before is spread into it:

```ts
db.query("SELECT name FROM items WHERE id = ?1", [ctx.id])
db.queryAll("SELECT id, name FROM items ORDER BY id LIMIT 50", [])
db.queryAll("SELECT id FROM items WHERE id IN (?1, ?2) LIMIT 2", [...ctx.data.pair])
```

`db.execute` in a handle and a worker's reads take theirs the same way.
Anything else is refused by the build, which shows the call to write
(`sql_parameters_not_list`).

When the build can read a query's SQL and tell where its parameters
come from (the id, a field of the data, a number), the server runs it
before your code is called at all: one exchange per request. When it
cannot (a parameter built in the function), your `prefetch` is run to
learn them: two exchanges. The build reads the SQL in any quotes, as
JavaScript reads it: double or single quotes, or a template over
several lines, its escapes decoded; the server runs the text your code
would have sent. The build names the actions of two trips, with why.
It is no mistake, and there is nothing to correct:

```
note: nothing to correct: the rows of these are read a little slower, after the handlers are asked which
  .find_item  a parameter that is not ctx.id, ctx.data.<field>, ctx.now, ctx.visitor, ctx.user or a number, as it is (src/find_item.ts:14)
```

The reasons are: a `for` loop; SQL that is not a SELECT; more than four
queries; a parameter that is not `ctx.id`, `ctx.data.<field>`,
`ctx.now`, `ctx.visitor`, `ctx.user` or a number, as it is; a returned
object the build cannot read; a parameter `route` makes in a way the
build does not follow. Comments are not read: a comment anywhere in a
`prefetch` does not change how its action runs.

Both give the same rows under the same names. One trip is faster, so
prefer a parameter that is `ctx.id` or `ctx.data.<field>` as it stands,
and let `route` put the finished value in the data.

`route` keeps the action to one trip when each value of the data a
query reads is one the build follows: a path parameter
(`req.params.id`), a field of the JSON body, or a `// query` parameter
passed on as it is (`req.params.q`), or with a string for when it is
missing: `req.params.q ?? "none"` (missing), `req.params.q || "none"`
(missing or empty), or `req.params.q ?? null` for no value: the query
is given NULL. One passed on as it is fails the action when the client
leaves it out. The server reads the query as `route` is given it,
`+` a space and `%20` decoded alike, the first `q` of several, so the
rows are the ones two trips would give. A query with characters that
are not ASCII (a browser sends them escaped), or a value too long to
send along, takes two trips. Anything else made in `route` (a call, a
join, a number) takes two.

The one place a comment is refused is between an annotation and its
function. Under an annotation come only its own directives (a route's
`// match`, `// query` and `// live`, a worker's `// timeout`, a cron's
`// every`) and then its function. Any other comment there, a
mistyped directive included, stops the build, which says to write it
above the annotation:

```ts
// Reads the order and its lines.
// [prefetch] .get_order
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
```

## The time: `now`

Each of the four functions is given the time of the action: `req.now`
in `route`, `ctx.now` in `prefetch`, `handle` and `render`. It is a
number of milliseconds since 1970 (Unix time), what `Date.now()`
returns, so `new Date(ctx.now)` works. Your code runs in UTC, whatever
the machine's time zone or `TZ` is, workers and replay too:
`getHours()`, `new Date(2026, 0, 1)` and `toLocaleString()` mean UTC.
It runs in American English (`en-US`) too, whatever the machine's
language is: `(1234.5).toLocaleString()` is `1,234.5` everywhere. For
another, name it: `toLocaleString("de-DE")`.
For another zone, name it:
`toLocaleString("en-US", { timeZone: "Europe/Berlin" })`.

The server takes it once, when the action starts, and gives the same
value to every function of that action, over one round trip or two,
however long the action waits for another to finish. The action's
log entry is stamped with it. So an expiry that `handle` checks and the
page `render` shows agree:

```ts
// [handle] .verify_login_code
export function handle(ctx: HandleContext, db: WriteDb): string {
  const entry = ctx.prefetched.entry;
  if (!entry) return "invalid_code";
  if (entry.expires_at < ctx.now) return "code_expired";   // both in ms
  ...
}
```

### Local time

A rule in local time ("open from 9", "until the end of the day") needs a
moment made from a date and an hour there. Two
days a year are an hour shorter or longer, so count in dates, and turn the
date into a moment last:

```ts
const clock = new Intl.DateTimeFormat("sv-SE",
  { timeZone: "Europe/Berlin", dateStyle: "short", timeStyle: "medium" });

/** What a clock there shows at a moment: "2026-12-24 18:00:00". */
export function local(ms: number): string {
  return clock.format(ms);
}

/** The moment a clock there shows a day and a time: "2026-12-24", "18:00". */
export function moment(day: string, time: string): number {
  const wanted = Date.parse(`${day}T${time}Z`);
  const ahead = (ms: number) => Date.parse(local(ms).replace(" ", "T") + "Z") - ms;
  return wanted - ahead(wanted - ahead(wanted));
}
```

Of an hour that comes twice, when the clocks go back, it gives one of the
two. One that is skipped becomes the hour after.

### Which write came first: `now_us`

The times of actions that write never go back, even when the machine's
clock is set back: a row a later action made never has an earlier `now`.
Two actions in the same millisecond have the same `now`, though, and a
busy server runs many in one.

`ctx.now_us` (`req.now_us` in `route`) is the same time to the
microsecond, and no two actions that write have the same one. The later
write always has the larger. Store it where the order matters: the
newest row, or what changed since a page last looked.

```ts
// [handle] .edit_note
db.execute("UPDATE notes SET text = ?2, changed_us = ?3 WHERE id = ?1",
  [ctx.id, ctx.data.text, ctx.now_us]);
```

```ts
// Every note changed since the last one seen, and none missed.
db.queryAll("SELECT id, text, changed_us FROM notes WHERE changed_us > ?1 ORDER BY changed_us LIMIT 100",
  [ctx.data.seen_us]);
```

The same query on `now` can miss a note for good: one written later in
the very millisecond last seen is not greater than it. Use `now` for
what a clock says (an expiry, a date on a page) and `now_us` for an
order. Rows one action writes share both; for a key, use
`ctx.random.id`.

### A time ahead of the clock

An action that only reads gets the clock as it is. It can be earlier
than a time a row holds, when the machine's clock was ahead and has been
set back: the times of writes then move on by almost nothing until the
clock has caught up. Past a minute the server logs it, once:
`mutation time: ... ms ahead of the clock`.

So a page that shows how long ago something happened, from
`ctx.now - row.created_at`, should take a negative answer as "just now".

After a restart the server goes on from the last time its log holds. If
the log was lost with the machine, or removed, it goes on from the
clock.

A `prefetch` may pass `ctx.now` to a query as it is, and the query still
runs in one round trip:

```ts
return { due: db.queryAll("SELECT id FROM reminders WHERE send_at <= ?1 LIMIT 50", [ctx.now]) };
```

Arithmetic on it (`ctx.now - 86_400_000`) and `ctx.now_us` give the
right value too, but the build does not read them, so the action takes
two round trips.
The action a worker names, and its failure action, are given
their own `ctx.now`, the time they run; the worker function itself is
not given one ([workers](workers.md)).

## Randomness: `random`

Beside `now`, each of the four functions is given the action's
randomness: `req.random` in `route`, `ctx.random` in `prefetch`,
`handle` and `render`, and in the `handle` of a worker's
completion and of a cron. Every value is drawn by a name you choose:

```ts
ctx.random.id("order")                  // a new id: 32 lowercase hex digits
ctx.random.int("login_code", 1000000)   // a whole number in [0, 1000000)
ctx.random.bytes("token", 32)           // 32 bytes, a Uint8Array
```

```ts
// [handle] .request_login_code
const code = String(ctx.random.int("login_code", 1000000)).padStart(6, "0");
```

The same call gives the same value in every function of one action:
`render` can show the id `handle` wrote by drawing it again. Another
name gives another value, and so does every other action. Nothing is
kept between calls, so adding a call changes no other call's value.

Use it instead of `Math.random()` or `crypto`. The framework can then
run a recorded action again and get the same writes and the same
page. A name is 1 to 64 characters' worth of UTF-8 bytes; `int` takes
an `n` from 1 to 2^32, `bytes` from 1 to 256. Anything else throws, and
the request fails with the reason.

Two things it is not. With the development key (`--development`, and no
`SECRET_KEY`) the values can be worked out from what a failure page shows, as cookies can
be forged. And a kept input (`--failures-inputs`) holds the seed, so it
reproduces every value the action drew: a code drawn this way is as
secret as those files. A value passed to a prefetch query makes the
action take two round trips. A `[worker]` function is not given
`random`, and may use the platform's.

## The clock and randomness in SQL

SQL can read the clock and draw randomness too, and a handler's may not,
in a prefetch, a handle or a cron: pass `ctx.now` or a value drawn from
`ctx.random` as a parameter. The build refuses the functions that do
nothing else, where the SQL names them, and in a view or a trigger it
uses: `CURRENT_TIMESTAMP`, `CURRENT_DATE`, `CURRENT_TIME`, `random()` and
`randomblob()`:

```
error[sql_clock_read]: a handler's SQL reads the clock
```

It refuses a column whose `DEFAULT` is one of them, or `datetime('now')`,
in `schema.sql`.

SQLite's date functions read the clock only when they are asked for the
time now: `'now'`, `'subsec'`, or no time at all (`unixepoch()`). The
build does not see that, because it may arrive as a value: a parameter,
or a column's. The server does, when the statement runs: the action
fails, nothing of it is saved, and the failure's record says:

```
[prefetch] .list_due: "due", the SQL asks for the current time ('now', a date function given no time, or a column's default): pass the action's time, ctx.now, as a parameter: SELECT id FROM reminders WHERE send_at <= datetime('now')
```

SQLite may not reach the clock on a table with no rows, so run such a
query once with a row in the table.

A date function that is given a time is allowed, and `ctx.now` is one,
in milliseconds:

```ts
db.queryAll("SELECT id FROM reminders WHERE send_at <= datetime(?1 / 1000, 'unixepoch') LIMIT 50", [ctx.now])
```

A date a client sends may be the word `now`: check it in `route`, or the
action fails. `'localtime'` is the zone of the machine the server runs on,
and nothing refuses it: turn a time into local time in your code
([above](#local-time)). For rows in a random order, read them and choose in
`handle` with `ctx.random`. A worker's own queries may ask for both, as
its code may.

## Rules of your own

What a handler expects of its rows, and which of your application's
rules go in the schema instead: [Where a rule goes](where-a-rule-goes.md).

## Work that waits

Calling another service, or anything else that takes time, is not for
`prefetch` or `handle`. It is a [worker](workers.md).
