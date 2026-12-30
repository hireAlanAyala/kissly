# Update one part of a page

A page can ask for one of its parts again. The part is a small action that
reads, like any other. There is no component to learn, and no new syntax.

A café has a closing list. Two people tick it off, each on a phone, and each
sees what the other did. This is from an app you can run
([the whole of it](https://github.com/hireAlanAyala/kissly/tree/main/examples/one-part)).

## One function draws the part

```ts
/** The part of the page that changes. */
export function task_list(tasks: Task[]): string {
  const rows = tasks.map((task) => task.done_at === null
    ? `<li id="task-${task.id}">${task.name} <button data-id="${task.id}" onclick="finish(this)">Done</button></li>`
    : `<li id="task-${task.id}"><s>${task.name}</s></li>`);
  const left = tasks.some((task) => task.done_at === null);
  return `<div id="tasks"><ul>${rows.join("")}</ul>${left ? "" : `<p id="all-done">All done.</p>`}</div>`;
}
```

The page's own `render` writes `${task_list(tasks)}` in its document. So the
list is there at the first load, with no second request. The `id` on the
outside is where a later answer goes.

It stands in the page's file, `src/show_list.ts`, because its button calls a
function of that page's script.

## The part is an action

`src/get_tasks.ts` answers with the list and nothing else:

```ts
// [route] .get_tasks
// match GET /lists/:id/tasks
// query opened_at
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id, data: { opened_at: Number(req.params.opened_at) } };
}

// [prefetch] .get_tasks
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    tasks: db.queryAll(
      `SELECT id, name, done_at FROM tasks
       WHERE list_id = ?1 AND (done_at IS NULL OR done_at >= ?2)
       ORDER BY place LIMIT 30`,
      [ctx.id, ctx.data.opened_at],
    ),
  };
}

// [handle] .get_tasks

// [render] .get_tasks
export function render(ctx: RenderContext, page: Page): void {
  page.html(task_list(ctx.prefetched.tasks), {});
}
```

## Each has its own query

The page asks for less:

```ts
    tasks: db.queryAll(
      `SELECT id, name, done_at FROM tasks
       WHERE list_id = ?1 AND done_at IS NULL
       ORDER BY place LIMIT 30`,
      [ctx.id],
    ),
```

**The first load shows what is left to do.** Nobody who opens the list at ten
needs what was done at nine.

**A later look also shows what was done since you opened the page**, crossed
out. A row does not vanish from under your thumb, and you see that Bob took the
bins out.

One shared query could not say both. Often the two are the same, and that is
fine: write it twice. You can then change one and leave the other.

- **Each says who may read.** The part has an address of its own. Where the
  page's query has `AND visitor = ?2`, the part's has it too.
- **A long rule that both must share** can be a `CREATE VIEW` in `schema.sql`,
  and both read the view.

## You say when it asks

```js
async function look() {
  await action.get_tasks(list, { opened_at });
}
async function finish(button) {
  await action.finish_task(button.dataset.id, {});
  await look();
}
async function watch() {
  while (!document.getElementById("all-done")) {
    await new Promise((wake) => setTimeout(wake, 2000));
    if (document.hidden) continue;
    try { await look(); } catch { /* the next look tries again */ }
  }
}
```

`list` and `opened_at` are signals that the page's `render` fills in, from
`ctx.id` and `ctx.now`. The body has `onload="watch()"`.

- **After your own action.** `finish_task` says what happened, in a message.
  Then the page looks again.
- **Every two seconds**, for what others do.
- **Not in a hidden tab.** The loop turns, and sends nothing.
- **Not once all is done.** What the page waited for is there, and the loop
  ends.

Only `get_tasks` draws the list on an open page. That matters: of two looks,
an older answer never replaces a newer one. If `finish_task` drew it too, a look
sent just before could put the button back.

A test lets the time pass with `after 2s`
([pages in a test](testing-pages.md)):

```test
after 2s
ann sees
    shows #task-$bins s
```

## What it costs

- **More code than elsewhere.** Kissly's live features are not as short, as
  clean or as automatic as those of a framework like
  [Convex](https://docs.convex.dev/realtime). There you write one query, and
  every screen that uses it changes when its data does. You write no timer and
  no second query.
- **A request for each look**, whether or not something changed. A hundred
  open pages that look every two seconds are 50 requests a second, and each
  runs the query and the `render`.
- **A delay.** Someone else's change shows at the next look.
- **A second request after your own action.**

Kissly does not compete on syntax. It competes on control. On this page you can
read what is asked for, how often, when it stops, and what each query reads. To
change one of them, you change that line.

## When to use it

| The page | Do |
|---|---|
| Shows what your own action changed, and nobody else changes it | Let [the action's `render`](after-a-write.md) send the piece. This is the default |
| Is light, and should look again | Ask for the whole page: `await action.show_list(list, {})`. No part, no second query. The page is not loaded again: what differs is changed |
| Is heavy, or the part should show something else than the first load | A part, as here |
| Must show a change the moment it is saved | [A live page](live-partial-updates.md) |
