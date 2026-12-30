import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, RenderContext, Page } from "kissly";
import { value } from "kissly";

type Task = { id: string; name: string; done_at: number | null };

// The page of one closing list. Its tasks are drawn by `task_list`, here
// and in get_tasks.ts, which the open page asks for them again.

/** The part of the page that changes. */
export function task_list(tasks: Task[]): string {
  const rows = tasks.map((task) => task.done_at === null
    ? `<li id="task-${task.id}">${task.name} <button data-id="${task.id}" onclick="finish(this)">Done</button></li>`
    : `<li id="task-${task.id}"><s>${task.name}</s></li>`);
  const left = tasks.some((task) => task.done_at === null);
  return `<div id="tasks"><ul>${rows.join("")}</ul>${left ? "" : `<p id="all-done">All done.</p>`}</div>`;
}

// [route] .show_list
// match GET /lists/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .show_list
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    size: db.query("SELECT count(*) AS count FROM tasks WHERE list_id = ?1", [ctx.id]),
    tasks: db.queryAll(
      `SELECT id, name, done_at FROM tasks
       WHERE list_id = ?1 AND done_at IS NULL
       ORDER BY place LIMIT 30`,
      [ctx.id],
    ),
  };
}

// [handle] .show_list

// [render] .show_list
export function render(ctx: RenderContext, page: Page): void {
  const { size, tasks } = ctx.prefetched;
  page.html(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Closing list</title>
</head>
<body onload="watch()">
<script type="kissly">
sig message = "";
sig list = ${value(ctx.id)};
sig opened_at = ${value(ctx.now)};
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
</script>
<h1>Closing list: ${size.count} tasks</h1>
${task_list(tasks)}
<p id="message" role="status">{{message}}</p>
</body>
</html>`, {});
}
