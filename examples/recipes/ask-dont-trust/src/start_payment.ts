import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// The order as it is once the bank was asked to charge: that part is
// not what this app shows, so the charge's name comes with the request.

// [route] .start_payment
// match POST /orders/:id
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { charge } = sent ?? {};
  if (typeof charge !== "string") return null;
  return { id: req.params.id, data: { charge } };
}

// [prefetch] .start_payment
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    known: db.query(`SELECT count(*) AS orders FROM orders
      WHERE id = ?1 OR charge_id = ?2`, [ctx.id, ctx.data.charge]),
  };
}

// [handle] .start_payment
export function handle(ctx: HandleContext, db: WriteDb) {
  if (ctx.prefetched.known.orders > 0) return "started_before";
  db.execute(`INSERT INTO orders (id, charge_id, payment, asked_at)
    VALUES (?1, ?2, 'charging', ?3)`, [ctx.id, ctx.data.charge, ctx.now]).expectRows(1);
  return "ok";
}

// [render] .start_payment
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.html(`<p id="payment">charging</p>`, {});
      return;
    case "started_before":
      page.html(`<p id="payment">This payment was started already.</p>`, {});
      return;
  }
}
