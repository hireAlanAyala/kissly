import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "kissly";
import { dollars } from "./lib/dollars.js";
import { promise } from "./lib/refund.js";

// [route] .show_booking
// match GET /bookings/:id
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .show_booking
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    booking: db.query(`SELECT starts_at, paid_cents, refund_cents, terms
      FROM bookings WHERE id = ?1`, [ctx.id]),
  };
}

// [handle] .show_booking
export function handle(ctx: HandleContext) {
  const { booking } = ctx.prefetched;
  if (!booking) return "not_found";
  if (booking.refund_cents !== null) return "cancelled";
  if (booking.starts_at <= ctx.now) return "begun";
  return "ok";
}

// [render] .show_booking
export function render(ctx: RenderContext, page: Page) {
  const { booking } = ctx.prefetched;
  switch (ctx.status) {
    case "ok":
      page.html(document(`${promise(booking)}
<button data-id="${ctx.id}" onclick="action.cancel_booking(this.dataset.id, {})">Cancel</button>`), {});
      return;
    case "cancelled":
      page.html(document(`Cancelled. You get ${dollars(booking.refund_cents)} back.`), {});
      return;
    case "begun":
      page.html(document("Your stay has begun."), {});
      return;
    case "not_found":
      page.html(document("There is no such booking."), {});
      return;
  }
}

const document = (words: string) => `<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>Your booking</title></head>
<body><div id="booking">${words}</div></body>
</html>`;
