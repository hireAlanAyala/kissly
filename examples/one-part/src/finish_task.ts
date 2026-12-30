import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// [route] .finish_task
// match POST /tasks/:id/done
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .finish_task
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    task: db.query("SELECT name, done_at FROM tasks WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .finish_task
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { task } = ctx.prefetched;
  if (!task) return "not_found";
  if (task.done_at !== null) return "already_done";
  db.execute("UPDATE tasks SET done_at = ?2 WHERE id = ?1", [ctx.id, ctx.now]).expectRows(1);
  return "ok";
}

// It says what happened. `get_tasks` draws the list.

// [render] .finish_task
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: `${ctx.prefetched.task.name}: done.` });
      return;
    case "already_done":
      page.sig({ message: `${ctx.prefetched.task.name}: somebody did it before you.` });
      return;
    case "not_found":
      page.sig({ message: "That task is not there any more." });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
