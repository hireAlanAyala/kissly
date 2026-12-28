import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [route] .pay
// match POST /payments/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .pay
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { payment: db.query("SELECT id FROM payments WHERE id = ?1", [ctx.id]) };
}

// [handle] .pay
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.payment) return "asked_before";
  db.execute("INSERT INTO payments (id, state, asked_at) VALUES (?1, 'asking', ?2)",
    [ctx.id, ctx.now]).expectRows(1);
  worker.ask_card(ctx.id, { key: ctx.id });
  return "ok";
}

// [render] .pay
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="payment">Your card is being charged.</p>`, {}); return;
    case "asked_before": page.html(`<p id="payment">This payment was started already.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
