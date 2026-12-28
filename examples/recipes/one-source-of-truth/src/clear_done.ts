import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { board } from "./get_board.js";

// [route] .clear_done
// match DELETE /tasks/done
export function route() {
  return {};
}

// [prefetch] .clear_done
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    left: db.queryAll(`SELECT id, name, col FROM tasks
      WHERE col <> 'done' ORDER BY place LIMIT 100`, []),
  };
}

// [handle] .clear_done
export function handle(ctx: HandleContext, db: WriteDb) {
  db.execute("DELETE FROM tasks WHERE col = 'done'", []).expectRows("any");
  return "ok";
}

// [render] .clear_done
export function render(ctx: RenderContext, page: Page) {
  page.html(board(ctx.prefetched.left), {});
}
