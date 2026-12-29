import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";

// A cancelled booking gets back what its terms say: the first, all of
// its price; the second, half.

// [route] .cancel
// match POST /bookings/:id/cancel
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .cancel
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    booking: db.query(
      "SELECT starts_at, paid_cents, refund_cents, terms FROM bookings WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .cancel
export function handle(ctx: HandleContext, db: WriteDb) {
  const booking = ctx.prefetched.booking;
  if (!booking) return "not_found";
  if (booking.refund_cents !== null) return "cancelled_before";
  if (ctx.now >= booking.starts_at) return "started";
  // Only a booking sold before the second terms has the first.
  const all_back = booking.terms === 1;
  const refund_cents = all_back ? booking.paid_cents : booking.paid_cents / 2;
  db.execute("UPDATE bookings SET refund_cents = ?2 WHERE id = ?1", [ctx.id, refund_cents])
    .expectRows(1);
  if (all_back) return { status: "ok_all_back", keep: true };
  return "ok";
}

// [render] .cancel
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="cancel">Cancelled. You get half back.</p>`, {}); return;
    case "ok_all_back": page.html(`<p id="cancel">Cancelled. You get all of it back.</p>`, {}); return;
    case "not_found": page.html(`<p id="cancel">There is no such booking.</p>`, {}); return;
    case "cancelled_before": page.html(`<p id="cancel">This booking was cancelled already.</p>`, {}); return;
    case "started": page.html(`<p id="cancel">It has started, and cannot be cancelled.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
