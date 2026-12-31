# One source of truth

**The server owns the data. The page shows it.**

Most UI bugs are two copies of the same fact that disagree. Keep one copy.

## Let the server drive

Call the action. Its answer draws the page. There is nothing to sync and nothing to refresh.

**One at a time? The first call disables it.**

```js
async function clear() {
  clearing = true;
  try { await action.clear_done(null, {}); }
  finally { clearing = false; }
}
```

```html
<button disabled="{{clearing}}" onclick="clear()">
  {{clearing ? "Clearing…" : "Clear done"}}
</button>
```

Say "Clearing…". Never say "Cleared". The browser doesn't know that. The server does.

A disabled button stops a second press. It doesn't stop a second tab. For a payment, make the data refuse it too.

**This is your default.** Forms, buttons, payments, approvals: all of them.

## Drive from the browser when a hand is on it

A dragged card can't wait for a server. Move it, then save it.

```js
async function drop(list) {
  const card = document.getElementById(held);
  const from = card.parentElement;
  const next = card.nextElementSibling;
  list.append(card);
  try {
    await action.move_task(card.id, { to: list.id });
  } catch (error) {
    // The next card may have moved too.
    const place = next?.parentElement === from ? next : null;
    if (error.nothingChanged) from.insertBefore(card, place);
    else message = "No answer came. Reload to see where it is.";
  }
}
```

You just made a second copy. Keep it short-lived:

- **The server says yes.** Done.
- **The server says no.** It draws the truth, and the card goes back.
- **Nothing was saved.** Put the card back.
- **No answer came.** Say so. Don't guess.

Dragging, drawing, typing in a table: that's the whole list.

## Pick one

**Would a tenth of a second feel wrong?**

- **No:** the server drives.
- **Yes:** the browser drives.

Decide per action, never per app.

## What the browser owns

The open tab. The held card. The half-typed word.

The server never had these, so they aren't copies. Put them in a `sig`, like `clearing` above.

## The code

"Clear done" answers with the new board:

```ts
// [route] .clear_done
// match DELETE /tasks/done
export function route() {
  return {};
}

// [prefetch] .clear_done
export function prefetch(ctx, db) {
  return {
    left: db.queryAll(`SELECT id, name, col FROM tasks
      WHERE col <> 'done' ORDER BY place LIMIT 100`, []),
  };
}

// [handle] .clear_done
export function handle(ctx, db) {
  db.execute("DELETE FROM tasks WHERE col = 'done'", []).expectRows("any");
  return "ok";
}

// [render] .clear_done
export function render(ctx, page) {
  page.html(board(ctx.prefetched.left), {});
}
```

A move draws the board only when the answer is no:

```ts
// [route] .move_task
// match PUT /tasks/:id
export function route(req) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { to } = sent ?? {};
  if (!["todo", "doing", "done"].includes(to)) return null;
  return { id: req.params.id, data: { to } };
}

// [prefetch] .move_task
export function prefetch(ctx, db) {
  return {
    tasks: db.queryAll(`SELECT id, name, col FROM tasks
      ORDER BY place LIMIT 100`, []),
  };
}

// [handle] .move_task
export function handle(ctx, db) {
  const { tasks } = ctx.prefetched;
  if (!tasks.some((task) => task.id === ctx.id)) return "gone";
  const doing = tasks
    .filter((task) => task.col === "doing" && task.id !== ctx.id);
  if (ctx.data.to === "doing" && doing.length >= 3) return "full";
  db.execute(`UPDATE tasks SET col = ?2,
    place = (SELECT max(place) + 1 FROM tasks)
    WHERE id = ?1`, [ctx.id, ctx.data.to]).expectRows(1);
  return "ok";
}

// [render] .move_task
export function render(ctx, page) {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "" });
      return;
    case "gone":
      page.html(board(ctx.prefetched.tasks), {});
      page.sig({ message: "That task was cleared." });
      return;
    case "full":
      page.html(board(ctx.prefetched.tasks), {});
      page.sig({ message: "Doing holds three tasks." });
      return;
  }
}
```

The limit of three lives in `handle`, and nowhere else.

[See the whole app](https://github.com/hireAlanAyala/kissly/tree/main/examples/recipes/one-source-of-truth)
