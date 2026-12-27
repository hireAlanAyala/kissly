# Show that a worker is running

You press a button, a worker does something slow, and the page shows a loading bar until it is done. No polling, and no reload.

**Keep the state in a row.** One small live piece of the page draws it. Everything else only changes it.

```sql
CREATE TABLE reports (
  id TEXT PRIMARY KEY,
  status TEXT NOT NULL CHECK (status IN ('working', 'ready', 'failed'))
) STRICT;
```

**1. The page** is an ordinary one, with a place for each answer. It opens the live piece when it loads:

```html
<script type="kissly">sig id = ${value(ctx.id)};
action.report_status(id, {});</script>
<button onclick="action.make_report(id, {})">Make the report</button>
<p id="note"></p>
<p id="report"></p>
```

**2. The button's action** marks the row, asks for the worker, and answers at once:

```ts
if (ctx.prefetched.report?.status === "working") return "ok"; // one at a time
db.execute(`INSERT INTO reports (id, status) VALUES (?1, 'working')
  ON CONFLICT (id) DO UPDATE SET status = 'working'`, [ctx.id]).expectRows(1);
worker.build_report(ctx.id, {});
return "ok";
```

```ts
page.html(`<p id="note">Started. You can leave this page.</p>`, {});
```

**3. The worker** does the slow work and names what happened:

```ts
// [worker] .build_report
// timeout 30s
// failed .report_failed
export async function build_report(ctx: WorkerContext<{}>) {
  await new Promise((done) => setTimeout(done, 3000)); // the slow work
  action.report_ready(ctx.id, {});
}
```

**4. That action** writes the row:

```ts
db.execute("UPDATE reports SET status = 'ready' WHERE id = ?1", [ctx.id])
  .expectRows(1);
```

**5. The live piece** is sent again whenever the row changes:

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

`report_failed` is step 4 with `'failed'`. Kissly runs it if the worker throws or runs out of time, so the bar never spins forever.

Each place on the page has one owner: the button's action writes `note`, the live piece writes `report`.
