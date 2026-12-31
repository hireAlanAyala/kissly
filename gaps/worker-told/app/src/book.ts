import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { worker } from "kissly";

// An hour costs 12.00. The card is charged for every hour booked.

// [route] .book
// match POST /bookings/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { hours } = sent ?? {};
  if (!Number.isInteger(hours)) return null;
  return { id: req.params.id, data: { hours } };
}

// [prefetch] .book
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .book
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking) return "booked_before";
  if (ctx.data.hours < 1 || ctx.data.hours > 4) return "hours_wrong";
  const total = ctx.data.hours * 1200;
  db.execute("INSERT INTO bookings (id, hours, total_cents, payment) VALUES (?1, ?2, ?3, 'charging')",
    [ctx.id, ctx.data.hours, total]).expectRows(1);
  worker.charge_card(ctx.id, { amount: total });
  return "ok";
}

// [render] .book
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="booking">Booked. Your card is being charged.</p>`, {}); return;
    case "booked_before": page.html(`<p id="booking">This booking was made already.</p>`, {}); return;
    case "hours_wrong": page.html(`<p id="booking">Book one to four hours.</p>`, {}); return;
  }
}
