import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, RenderContext, Page } from "kissly";
import { task_list } from "./show_list.js";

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
