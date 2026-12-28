import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

// [route] .show_booking
// match GET /bookings/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .show_booking
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT hold_until FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .show_booking
export function handle(ctx: HandleContext): string {
  return ctx.prefetched.booking ? "ok" : "not_found";
}

// [render] .show_booking
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": {
      const held = ctx.prefetched.booking.hold_until > ctx.now;
      page.html(`<p id="booking">${held ? "Held for you." : "No longer held."}</p>`, {});
      return;
    }
    case "not_found": page.html(`<p id="booking">There is no such booking.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
