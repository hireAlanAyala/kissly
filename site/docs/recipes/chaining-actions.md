# Chaining actions

One thing leads to the next: save and then refresh, order and then charge, upload and then resize. The only question is **who starts the next step**.

| The next step | Who starts it |
|:---|:---|
| Must be saved with the first, or neither | Nobody: one action does both |
| Follows the answer, while the page is open | The page |
| Is slow, or must happen even if they leave | A worker |

The code below makes a report. A payment, an email or an export has the same shape.

## Both or neither: one action

Everything one action writes is saved together, and so is the worker it starts:

```ts
// One at a time.
if (ctx.prefetched.report?.status === "working") return "ok";
db.execute(`INSERT INTO reports (id, status) VALUES (?1, 'working')
  ON CONFLICT (id) DO UPDATE SET status = 'working'`, [ctx.id])
  .expectRows(1);
worker.build_report(ctx.id, {});
return "ok";
```

## The page starts the next

`await` waits until the first answer is on the page:

```js
async function make() {
  sending = true;
  try {
    await action.make_report(id, {});
    await action.count_reports(null, {});
  } finally { sending = false; }
}
```

It says the first action answered, not that it did what you asked. So the next action checks the rows for itself.

## A worker starts the next

The worker does the slow thing, then calls the action that writes how it ended:

```ts
// [worker] .build_report
// timeout 30s
// failed .report_failed
export async function build_report(ctx: WorkerContext<{}>) {
  await new Promise((done) => setTimeout(done, 3000)); // the slow work
  action.report_ready(ctx.id, {});
}
```

```ts
db.execute("UPDATE reports SET status = 'ready' WHERE id = ?1",
  [ctx.id]).expectRows(1);
```

If the worker throws or runs out of time, Kissly calls `report_failed`. The chain always has an end.

## Show where the chain is

**A short wait is a signal.** `sending`, above, is on until the answers are in:

```html
<button onclick="make()" disabled="{{sending}}">Make the report</button>
```

**A long wait is a row.** It is still right after a reload. A small live piece of the page draws it, and is sent again whenever it changes:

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

The page opens it when it loads, with `action.report_status(id, {})`.

**Say `unknown` when you don't know.** A payment that ran out of time may have gone through. Don't call it declined.
