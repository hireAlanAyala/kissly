import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";

// [route] .ask
// match POST /waits/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .ask
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { wait: db.query("SELECT id FROM waits WHERE id = ?1", [ctx.id]) };
}

// [handle] .ask
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.wait) return "asked_before";
  db.execute("INSERT INTO waits (id, state, asked_at, ends_at) VALUES (?1, 'waiting', ?2, 0)",
    [ctx.id, ctx.now]).expectRows(1);
  return "ok";
}

// [render] .ask
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="wait">You will be offered the time.</p>`, {}); return;
    case "asked_before": page.html(`<p id="wait">You asked already.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
