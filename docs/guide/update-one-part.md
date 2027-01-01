# Update one part of a page

One part of an open page can follow the database, while the rest stays as it was
loaded. The part is a small action that reads, with the line `// live`. The page
calls it once. The server then sends the part again when what it shows changes.

A café has a closing list. Two people tick it off, each on a phone, and each
sees at once what the other did. This is from an app you can run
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

The page's `render` writes `${task_list(tasks)}` too, for the first load.

## The part is an action

`src/get_tasks.ts` answers with the list alone:

```ts
// [route] .get_tasks
// match GET /lists/:id/tasks
// live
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
export function handle(): string {
  return "ok";
}

// [render] .get_tasks
export function render(ctx: RenderContext, page: Page): void {
  page.html(task_list(ctx.prefetched.tasks), {});
}
```

The page opens it when it has loaded:

```html
<body onload="action.get_tasks(list, { opened_at })">
```

`list` and `opened_at` are signals the page's `render` fills in, from
`ctx.id` and `ctx.now`.

## Each has its own query

The page's query has `done_at IS NULL` alone: **the first load shows what is left
to do.** The part's query **also shows what was done since you opened the page**,
crossed out, so a row does not vanish from under your thumb. Where both should
show the same, write it twice.

## Check who asks, in both queries

**The part has an address of its own, and anybody can ask for it.** Whatever the
page's query checks, the part's query must check too. If the page has
`AND visitor = ?2`, so has the part.

We tried it without. The page told a stranger "not found"; the part's address
gave them the row and every later change. Nothing warned us.

## Gotchas

**A first call that fails is not made again.** If its handler throws, the page
shows the failure's notice and never follows. To ask again, write this, and
`onload="follow()"`:

```js
async function follow() {
  try { await action.get_tasks(list, { opened_at }); }
  catch { setTimeout(follow, 5000); }
}
```

For a server that is away this is not needed: the page asks until it is back.

**A notice can stay after the part follows again**: the one of a failed first
call, and "No answer came. Please try again." after 30 seconds with no server or
no place. The part is right, and a reload clears it. This is our fault, not
mended yet.

**There are 64 places on a server, and 4 for one browser.** An open page holds
one, in a hidden tab too. A fifth tab keeps the list it was
loaded with. After some seconds it says "This page is not receiving live
updates." Its buttons work, but the row you finished keeps its button. Close
another tab and it follows, within about a minute.

**Another action cannot draw inside the part.** Its markup is left out, and only
`kissly dev` says so, in the browser's console. So `finish_task` sends a message
with `page.sig`, and the part draws the list.

**An action follows one thing at a time.** Called for a second list, `get_tasks`
stops following the first.

**Every save to `tasks` renders the part for every open page**, also for
another list. What comes out the same is not sent. Keep the query and the
`render` light.

**Do not print `ctx.now` or a random value in the part.** It is then sent at each
save to the table.

**The first answer draws the part at once.** It holds what changed while the page
loaded. If its query finds more than the page's did, the list jumps. Here
`opened_at` is the moment the page was made, so it does not.

**The part's `id` must be on the page.** Otherwise nothing is drawn.

**After a restart the part follows again by itself.** After a deploy that changed
a page's script, an open page asks to be reloaded.

## Test it

After Bob presses "Done" ([pages in a test](testing-pages.md)):

```test
ann sees
    shows #task-$bins s
```

## What it costs

More code than in [Convex](https://docs.convex.dev/realtime), where one query
updates every screen that uses it. Here you write a second query and a call, and
any save to the table does the work again. In return you can read which part
follows, what it shows and to whom.

## When to use it

| The page | Do |
|---|---|
| Shows what your own action changed | Let [the action's `render`](after-a-write.md) send the piece. This is the default |
| Has one part that must follow what others do | A live part |
| Must follow as a whole | [A live page](live-partial-updates.md) |

A live page takes a place too. For more than 64 open at once, leave out `// live`
and call the action on a timer: each call is then a request, changed or not.
