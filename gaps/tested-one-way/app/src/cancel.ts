import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";

// A day or more before the start, all the money comes back. Later, half.
// Once it has started, nothing, and it cannot be cancelled.
function owed(booking: { starts_at: number; paid_cents: number }, now: number): number {
  if (booking.starts_at - now >= 24 * 3600000) return booking.paid_cents;
  return booking.paid_cents / 2;
}

// [route] .cancel
// match POST /bookings/:id/cancel
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .cancel
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    booking: db.query("SELECT starts_at, paid_cents, state FROM bookings WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .cancel
export function handle(ctx: HandleContext, db: WriteDb): string {
  const booking = ctx.prefetched.booking;
  if (!booking) return "not_found";
  if (booking.state !== "paid") return "cancelled_before";
  if (ctx.now >= booking.starts_at) return "started";
  const back = owed(booking, ctx.now);
  db.execute("UPDATE bookings SET state = 'cancelled', refund = 'asking', back_cents = ?2 WHERE id = ?1",
    [ctx.id, back]).expectRows(1);
  worker.refund_card(ctx.id, { amount: back });
  return "ok";
}

// [render] .cancel
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": {
      const back = owed(ctx.prefetched.booking, ctx.now);
      page.html(`<p id="cancel">Cancelled. £${(back / 100).toFixed(2)} comes back.</p>`, {});
      return;
    }
    case "not_found": page.html(`<p id="cancel">There is no such booking.</p>`, {}); return;
    case "cancelled_before": page.html(`<p id="cancel">This booking was cancelled already.</p>`, {}); return;
    case "started": page.html(`<p id="cancel">It has started, and cannot be cancelled.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
