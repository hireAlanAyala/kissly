// One item, read by its id.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

// [route] .get_item
// match GET /items/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .get_item
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    item: db.query(
      "SELECT name, price_cents, weight, sold_out FROM items WHERE id = ?1",
      [ctx.id],
    ),
  };
}

// [handle] .get_item
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.item) return "not_found";
  return "ok";
}

// [render] .get_item
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.html(ctx.prefetched.item.sold_out ? "<p>Sold out</p>" : "<p>For sale</p>", {});
      return;
    case "not_found":
      page.html("<p>That item is not there.</p>", {});
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
