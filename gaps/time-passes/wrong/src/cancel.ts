import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { assert } from "tigerweb-node";

// A booking can be cancelled until it starts.

// [route] .cancel
// match POST /bookings/:id/cancel
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .cancel
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT starts_at, state FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .cancel
export function handle(ctx: HandleContext, db: WriteDb): string {
  const booking = ctx.prefetched.booking;
  if (!booking) return "not_found";
  if (booking.state !== "booked") return "cancelled_before";
  const minutes_left = Math.floor((booking.starts_at - ctx.now) / 60000);
  assert(minutes_left >= 0);
  if (ctx.now >= booking.starts_at + 60000) return "started";
  db.execute("UPDATE bookings SET state = 'cancelled' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}

// [render] .cancel
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="cancel">Cancelled.</p>`, {}); return;
    case "not_found": page.html(`<p id="cancel">There is no such booking.</p>`, {}); return;
    case "cancelled_before": page.html(`<p id="cancel">This booking was cancelled already.</p>`, {}); return;
    case "started": page.html(`<p id="cancel">It has started, and cannot be cancelled.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
