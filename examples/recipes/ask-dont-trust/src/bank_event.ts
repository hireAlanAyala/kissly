import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { worker } from "kissly";

// [route] .bank_event
// match POST /bank
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  return { data: { charge: String(sent?.charge) } };
}

// [prefetch] .bank_event
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    order: db.query(`SELECT id, charge_id, payment FROM orders
      WHERE charge_id = ?1`, [ctx.data.charge]),
  };
}

// [handle] .bank_event
export function handle(ctx: HandleContext, db: WriteDb) {
  const { order } = ctx.prefetched;
  if (order?.payment === "charging") {
    worker.ask_bank(order.id, { charge: order.charge_id });
  }
  return "ok";
}

// [render] .bank_event
export function render(ctx: RenderContext, page: Page) {
  page.html(`<p id="received">Received.</p>`, {});
}
