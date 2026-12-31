import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { board } from "./get_board.js";

// [route] .add_task
// match POST /tasks/:id
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { name } = sent ?? {};
  // The form sends no other: it asks for a name, of 60 characters at most.
  if (typeof name !== "string" || name === "" || name.length > 60) return null;
  // Pasted text can hold a character no page may show.
  return { id: req.params.id, data: { name: name.replace(/\p{Cc}/gu, " ") } };
}

// [prefetch] .add_task
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    tasks: db.queryAll(`SELECT id, name, col FROM tasks
      ORDER BY place LIMIT 100`, []),
  };
}

// [handle] .add_task
export function handle(ctx: HandleContext, db: WriteDb) {
  if (ctx.prefetched.tasks.some((task: any) => task.id === ctx.id)) return "added_before";
  if (ctx.prefetched.tasks.length >= 100) return "too_many";
  db.execute(`INSERT INTO tasks (id, name, col, place) VALUES (?1, ?2, 'todo',
    (SELECT coalesce(max(place), 0) + 1 FROM tasks))`, [ctx.id, ctx.data.name])
    .expectRows(1);
  return "ok";
}

// [render] .add_task
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok": {
      const added = { id: ctx.id, name: ctx.data.name, col: "todo" };
      page.html(board([...ctx.prefetched.tasks, added]), {});
      return;
    }
    case "added_before":
      page.html(board(ctx.prefetched.tasks), {});
      return;
    case "too_many":
      page.sig({ message: "The board holds a hundred tasks." });
      return;
  }
}
