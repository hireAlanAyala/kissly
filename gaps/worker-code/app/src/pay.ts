import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [route] .pay
// match POST /payments/:id
export function route(req: RouteRequest): RouteResult | null {
  const { card } = JSON.parse(req.body);
  if (typeof card !== "string" || card.length < 1 || card.length > 40) return null;
  return { id: req.params.id, data: { card } };
}

// [prefetch] .pay
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { payment: db.query("SELECT id FROM payments WHERE id = ?1", [ctx.id]) };
}

// [handle] .pay
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.payment) return "asked_before";
  db.execute("INSERT INTO payments (id, card, state) VALUES (?1, ?2, 'asking')",
    [ctx.id, ctx.data.card]).expectRows(1);
  worker.charge_card(ctx.id, { card: ctx.data.card });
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
