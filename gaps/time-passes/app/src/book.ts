import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// [route] .book
// match POST /bookings/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { minutes_ahead } = sent ?? {};
  if (!Number.isInteger(minutes_ahead) || minutes_ahead < 1 || minutes_ahead > 43200) return null;
  return { id: req.params.id, data: { minutes_ahead } };
}

// [prefetch] .book
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .book
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking) return "booked_before";
  db.execute("INSERT INTO bookings (id, starts_at, state) VALUES (?1, ?2, 'booked')",
    [ctx.id, ctx.now + ctx.data.minutes_ahead * 60000]).expectRows(1);
  return "ok";
}

// [render] .book
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="booking">Booked.</p>`, {}); return;
    case "booked_before": page.html(`<p id="booking">This booking was made already.</p>`, {}); return;
  }
}
