import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { TERMS_TODAY } from "./lib/refund.js";
import { PRICE } from "./show_cabin.js";

// [route] .book
// match POST /bookings/:id
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { starts, terms } = sent ?? {};
  const starts_at = Date.parse(starts);
  if (Number.isNaN(starts_at)) return null;
  return { id: req.params.id, data: { starts_at, terms } };
}

// [prefetch] .book
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    booking: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .book
export function handle(ctx: HandleContext, db: WriteDb) {
  if (ctx.prefetched.booking) return "ok"; // saved already
  const { starts_at, terms } = ctx.data;
  if (terms !== TERMS_TODAY) return "terms_changed";
  if (starts_at <= ctx.now) return "day_over";
  db.execute(`INSERT INTO bookings (id, starts_at, paid_cents, terms)
    VALUES (?1, ?2, ?3, ?4)`,
    [ctx.id, starts_at, PRICE, TERMS_TODAY]).expectRows(1);
  return "ok";
}

// [render] .book
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.html(`<p id="answer">
        <a href="/bookings/${ctx.id}">Your booking</a></p>`, {});
      return;
    case "terms_changed":
      page.html(`<p id="answer">
        The terms have changed. Load the page again.</p>`, {});
      return;
    case "day_over":
      page.html(`<p id="answer">
        That day is over. Choose a later one.</p>`, {});
      return;
  }
}
