# Actions: what may each of the four functions do?

An action is four plain functions. **Each says what happens next, and Kissly
makes it happen.** Saying nothing is refused. The server calls them in this
order and does the work between them.

| Function | It is given | It returns |
|---|---|---|
| `route(req)` | `req.params`, `req.body` (text) | `{ id, data }`, or `null` to turn the request away |
| `prefetch(ctx, db)` | `ctx.id`, `ctx.data` | Queries, each under a name. The server runs them |
| `handle(ctx, db)` | The same, and the rows in `ctx.prefetched` | A status. It writes with `db.execute` |
| `render(ctx, page)` | The same, and `ctx.status` | Nothing. It writes on [`page`](after-a-write.md#what-a-render-writes-page-in-order) |

Each also has `visitor` and `user` ([sessions](sessions.md)), `now`
([time](time.md)) and `random` (below). Keep the parameters' names `ctx`, `db`
and `page`: the build reads them.

A `handle` that decides nothing may be left out: keep its annotation, and it
answers `"ok"`.

## None of them waits, or looks outside

An action run again gives the same answer. That is what lets a failure be
replayed and a page be sent again. So these are refused, by the build in your
function and by the server in any helper it calls:

| Not | But |
|---|---|
| `Date.now()`, `new Date()` | `ctx.now`; `new Date(ctx.now)` is fine |
| `Math.random()`, `crypto.randomUUID()` | `ctx.random` |
| `fetch`, `await`, a promise, a timer | A [worker](workers.md) |
| In SQL: `random()`, `CURRENT_TIMESTAMP`, `'now'` | The same values, as a parameter |

**Nothing stops these, and they are wrong as well**: a counter or a cache at
the top of a file, reading a file, `process.env`, `'localtime'` in SQL. A
setting is a constant in a file you import, or a row when it changes without a
deployment. A service's key belongs to the worker, which may read
`process.env`.

## None of them passes an error up

Only you know what the visitor should be told. When something goes wrong,
`route` returns `null`, `handle` returns a status, `render` writes what the
person sees.

- **The build refuses a `throw` in the four functions, and a `catch` that says
  nothing**: an empty one, or one that only returns.
- **A function they call may throw**, as `JSON.parse` does for a body that is
  not JSON. The caller settles it:

  ```ts
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  ```

- **The build reads the four functions' own lines, not what they call.** A
  throw nobody catches fails the request, with a [record](failures.md).
- `assert` stays, for what can only be a [bug](rules.md).

## `route`: the shape of the request

- The id is 32 lowercase hex digits, or left out: then `ctx.id` is `null`. A
  path's `:id` that is anything else matches no route.
- `null` is for a request that no page of yours sends. Whoever sent it is told
  "This could not be done". What a person typed goes through, and `handle`
  answers it in words ([forms](forms.md#say-what-is-wrong-beside-each-field)).
- `// query q` under its `// match` line gives the address's `?q=` as
  `req.params.q`. Where two routes match one address, fixed text wins:
  `/items/new` over `/items/:id`.
- Give a field that may be missing a value: `note: parsed.note ?? null`.

## `prefetch`: the rows

```ts
// [prefetch] .transfer_inventory
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    source: db.query("SELECT id, inventory FROM products WHERE id = ?1", [ctx.id]),
    target: db.query("SELECT id, inventory FROM products WHERE id = ?1", [ctx.data.target_id]),
  };
}
```

- **One `return` of an object written out**, the same queries on every request,
  at most 16. No query in an `if` or a loop. Nothing to read is `return {};`.
- **The SQL is one string, its values in a list**: `?1` is the first. No
  `${...}`, no `+`.
- **A query cannot use another's rows.** Write one statement: a join, a
  subquery.
- **`db.query` is for one row, or `null`.** A second row fails the request, as
  one of several is a wrong answer that looks right. Ask by a key, or say which:
  `ORDER BY created_at DESC LIMIT 1`.
- **`db.queryAll` ends with `LIMIT` and a number written out.** Rows past it are
  dropped in silence. Where that matters, ask for one more than you take, and
  answer with a status when it comes. A long list: [pagination](pagination.md).
- **Say the order.** Without `ORDER BY`, rows come in any.
- **A list of ids** goes in as JSON text:
  `WHERE id IN (SELECT value FROM json_each(?1)) LIMIT 50`.
- **A name that is not there throws**: a column, or a query. An empty column is
  `null`. To ask, write `"paid_at" in row`.

The build notes the actions whose rows are read a little slower. That is no
mistake. The fast ones give their queries `ctx.id`, `ctx.data.<field>`,
`ctx.now`, `ctx.visitor` or `ctx.user` as they stand, and work nothing out.

## Values

SQL takes `null`, a number, a string, a boolean, a bigint and a `Uint8Array`.
`undefined` and `NaN` fail the action, so a misspelt name is never stored as
`NULL`.

A JavaScript number is exact up to 9007199254740991. Read a larger whole number
as text, and give a bigint back:

```ts
db.query("SELECT CAST(balance AS TEXT) AS balance FROM accounts WHERE id = ?1", [ctx.id])
// in handle: BigInt(ctx.prefetched.account.balance) + 1n
```

## `handle`: decide, then write

- **All refusals come before the first write.** A status other than `"ok"`
  saves nothing, and the build refuses one after a write. To save all the same,
  as a wrong try that is counted: `return { status: "code_wrong", keep: true };`.
- **It does not see its own writes.** They run after it returns, in order. Work
  the new value out from the row you read.
- **Each write says how many rows it changes**, `.expectRows(1)` or
  `.expectRows("any")`, but for an `INSERT` of one row. Another number fails the
  action. Rows that a trigger or `ON DELETE CASCADE` changes are not counted.
- **For "insert or change", write `ON CONFLICT (id) DO UPDATE`.** `REPLACE` is
  refused.
- `"ok"` after `worker.<name>(...)` means asked for, not done.
- **Its answer is a status, and beside it only `keep` and
  [`session`](sessions.md).** Any other field is refused.

## A status, and the render that shows it

A status is a word of yours, `"sold_out"`, written out at each `return`. The
render has a branch for every one and for no other. The build holds the two
together, so it must be able to read the test:

```ts
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html("<p>Ordered</p>", {}); return;
    case "sold_out": page.html("<p>Sold out</p>", {}); return;
  }
}
```

- Nothing follows the last branch: a render that writes nothing fails.
- Test `ctx.status` itself, in the render. `if (ctx.status === "ok")` counts
  too; `default:`, `!==` and a test in a helper do not.
- A function that several handles share returns what is wrong, and each handle
  returns the status: `case "name_missing": return "name_missing";`.
- Every page is sent as HTTP 200. Tell the person on the page.

## `random`: ids and codes

```ts
ctx.random.id("order")                  // a new id
ctx.random.int("login_code", 1000000)   // a whole number, 0 to 999999
ctx.random.bytes("token", 32)           // a Uint8Array
```

The same name gives the same value in all four functions of one action, so
`render` can show what `handle` wrote. Another name, or another action, gives
another. `int` goes to 2^32, `bytes` to 256.

A failure kept with `--failures=inputs` can give these values back: keep such a
file as secret as the codes in it.

## Cut a feature into actions

- **One thing a person does is one action.** Not one `change_repair` that is
  told in its data what to do: each has its own refusals, words and tests.
- **A page is an action** that only reads. A GET may not write.
- **A [worker](workers.md) is one call to somebody outside**, and decides
  nothing. What came of it is an action for each way it can end.
- **A [cron](cron.md) is for one kind of owed work.** Somebody waits: ask for
  the worker in the action. Nobody waits, or it must be tried until it works:
  write a row, and let a cron ask.
- **What changes over time is a column with a list of values**, one for each
  thing that changes: a repair is `asked`, `priced`, `ready`; its charge is
  `none`, `asking`, `unknown`, `paid`.
- Name the file after the action. What several use is a plain function in
  `src/lib/`.
