import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [route] .make_report
// match POST /reports/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .make_report
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { report: db.query("SELECT status FROM reports WHERE id = ?1", [ctx.id]) };
}

// [handle] .make_report
export function handle(ctx: HandleContext, db: WriteDb): string {
  // One at a time.
  if (ctx.prefetched.report?.status === "working") return "ok";
  db.execute(`INSERT INTO reports (id, status) VALUES (?1, 'working')
    ON CONFLICT (id) DO UPDATE SET status = 'working'`, [ctx.id])
    .expectRows(1);
  worker.build_report(ctx.id, {});
  return "ok";
}

// [render] .make_report
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.html(`<p id="note">Started. You can leave this page.</p>`, {});
      return;
  }
}
