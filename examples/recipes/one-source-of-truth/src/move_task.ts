import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { board } from "./get_board.js";

// [route] .move_task
// match PUT /tasks/:id
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { to } = sent ?? {};
  if (!["todo", "doing", "done"].includes(to)) return null;
  return { id: req.params.id, data: { to } };
}

// [prefetch] .move_task
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    tasks: db.queryAll(`SELECT id, name, col FROM tasks
      ORDER BY place LIMIT 100`, []),
  };
}

// [handle] .move_task
export function handle(ctx: HandleContext, db: WriteDb) {
  const { tasks } = ctx.prefetched;
  if (!tasks.some((task: any) => task.id === ctx.id)) return "gone";
  const doing = tasks
    .filter((task: any) => task.col === "doing" && task.id !== ctx.id);
  if (ctx.data.to === "doing" && doing.length >= 3) return "full";
  db.execute(`UPDATE tasks SET col = ?2,
    place = (SELECT max(place) + 1 FROM tasks)
    WHERE id = ?1`, [ctx.id, ctx.data.to]).expectRows(1);
  return "ok";
}

// [render] .move_task
export function render(ctx: RenderContext, page: Page) {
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
