import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { dollars } from "./lib/dollars.js";
import { refund } from "./lib/refund.js";

// [route] .cancel_booking
// match POST /bookings/:id/cancel
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .cancel_booking
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    booking: db.query(`SELECT starts_at, paid_cents,
      refund_cents, terms FROM bookings
      WHERE id = ?1`, [ctx.id]),
  };
}

// [handle] .cancel_booking
export function handle(ctx: HandleContext, db: WriteDb) {
  const { booking } = ctx.prefetched;
  if (!booking) return "closed";
  if (booking.starts_at <= ctx.now) return "closed";
  if (booking.refund_cents !== null) return "closed";
  const back = refund(booking, ctx.now);
  db.execute(`UPDATE bookings SET refund_cents = ?2
    WHERE id = ?1`, [ctx.id, back]).expectRows(1);
  return "ok";
}

// [render] .cancel_booking
export function render(ctx: RenderContext, page: Page) {
  const { booking } = ctx.prefetched;
  switch (ctx.status) {
    case "ok": {
      const back = refund(booking, ctx.now);
      page.html(`<div id="booking">
        Cancelled. You get ${dollars(back)} back.</div>`, {});
      return;
    }
    case "closed":
      page.html(`<div id="booking">
        This can't be cancelled any more.</div>`, {});
      return;
  }
}
