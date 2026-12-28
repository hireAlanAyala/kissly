import type { RouteRequest, PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// [route] .get_order
// match GET /orders/:id
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .get_order
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT payment FROM orders WHERE id = ?1", [ctx.id]) };
}

// [handle] .get_order
export function handle() {
  return "ok";
}

// [render] .get_order
export function render(ctx: RenderContext, page: Page) {
  page.html(`<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>Order</title></head>
<body><p id="payment">${ctx.prefetched.order?.payment ?? "no order"}</p></body>
</html>`, {});
}
