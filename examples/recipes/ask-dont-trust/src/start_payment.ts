import type { RouteRequest, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";

// The order as it is once the bank was asked to charge: that part is
// not what this app shows, so the charge's name comes with the request.

// [route] .start_payment
// match POST /orders/:id
export function route(req: RouteRequest) {
  return { id: req.params.id, data: { charge: String(JSON.parse(req.body).charge) } };
}

// [prefetch] .start_payment
export function prefetch() {
  return {};
}

// [handle] .start_payment
export function handle(ctx: HandleContext, db: WriteDb) {
  db.execute(`INSERT INTO orders (id, charge_id, payment, asked_at)
    VALUES (?1, ?2, 'charging', ?3)`, [ctx.id, ctx.data.charge, ctx.now]).expectRows(1);
  return "ok";
}

// [render] .start_payment
export function render(ctx: RenderContext, page: Page) {
  page.html(`<p id="payment">charging</p>`, {});
}
