# Loading states

Someone pressed a button. Until the work is done, the page owes them three things: it started, it is still going, and how it ended.

**The pattern: ask what a reload should show.**

| If they reload now | Keep it in | For example |
|:---|:---|:---|
| Nothing is loading any more | a signal | saving, searching, adding to a cart |
| It should still say loading | a row | a payment, an export, an email, an upload |

Most buttons need only the signal.

## A short wait: a signal

From the click to the answer. The page's script has `sig sending = false;`. Turn it on, call the action, turn it off:

```js
async function make() {
  sending = true;
  try { await action.make_report(id, {}); }
  finally { sending = false; }
}
```

```html
<button onclick="make()" disabled="{{sending}}">Make the report</button>
```

How it ended is the action's to say, in its answer:

```ts
page.html(`<p id="note">Started. You can leave this page.</p>`, {});
```

## A long wait: a row

The work goes on after the answer, in a worker. The person may reload, or come back tomorrow, so the page can't be what remembers.

```sql
CREATE TABLE reports (
  id TEXT PRIMARY KEY,
  status TEXT NOT NULL CHECK (status IN ('working', 'ready', 'failed'))
) STRICT;
```

**The click** writes that it started:

```ts
// One at a time.
if (ctx.prefetched.report?.status === "working") return "ok";
db.execute(`INSERT INTO reports (id, status) VALUES (?1, 'working')
  ON CONFLICT (id) DO UPDATE SET status = 'working'`, [ctx.id])
  .expectRows(1);
worker.build_report(ctx.id, {});
return "ok";
```

**The worker** does the slow thing, and ends by calling an action:

```ts
// [worker] .build_report
// timeout 30s
// failed .report_failed
export async function build_report(ctx: WorkerContext<{}>) {
  await new Promise((done) => setTimeout(done, 3000)); // the slow work
  action.report_ready(ctx.id, {});
}
```

**That action** writes how it ended:

```ts
db.execute("UPDATE reports SET status = 'ready' WHERE id = ?1",
  [ctx.id]).expectRows(1);
```

**One small live piece** draws the row, and is sent again whenever it changes. The page opens it when it loads, with `action.report_status(id, {})`:

```ts
// [route] .report_status
// match GET /reports/:id/status
// live
```

```ts
const show: Record<string, string> = {
  none: ``,
  working: `<progress></progress>`,
  ready: `Your report is ready.`,
  failed: `That did not work. Try again.`,
};
const status = ctx.prefetched.report?.status ?? "none";
page.html(`<p id="report">${show[status]}</p>`, {});
```

## For every loading state

- **Always have a way out.** `finally` turns the signal off when no answer comes. `report_failed` writes `'failed'` when the worker throws or runs out of time. Nothing spins forever.
- **Say `unknown` when you don't know.** A payment that ran out of time may have gone through. Don't call it declined.
- **Give each place on the page one owner.** The click writes `note`, the live piece writes `report`.
