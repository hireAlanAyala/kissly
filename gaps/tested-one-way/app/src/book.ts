import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// A booking of two hours, paid: 24.00. How it was paid is not this case's.

// [route] .book
// match POST /bookings/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { hours_ahead } = sent ?? {};
  if (!Number.isInteger(hours_ahead) || hours_ahead < 1 || hours_ahead > 720) return null;
  return { id: req.params.id, data: { hours_ahead } };
}

// [prefetch] .book
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .book
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking) return "booked_before";
  db.execute(`INSERT INTO bookings (id, starts_at, paid_cents, back_cents, state, refund)
    VALUES (?1, ?2, 2400, 0, 'paid', 'none')`,
    [ctx.id, ctx.now + ctx.data.hours_ahead * 3600000]).expectRows(1);
  return "ok";
}

// [render] .book
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="booking">Booked and paid.</p>`, {}); return;
    case "booked_before": page.html(`<p id="booking">This booking was made already.</p>`, {}); return;
  }
}
