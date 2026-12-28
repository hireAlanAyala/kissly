import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";

// A booking is held for fifteen minutes, and a mail says so.

// [route] .book
// match POST /bookings/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .book
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .book
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking) return "booked_before";
  db.execute("INSERT INTO bookings (id, hold_until) VALUES (?1, ?2)",
    [ctx.id, ctx.now + 15 * 60000]).expectRows(1);
  db.execute("INSERT INTO mails (id, state) VALUES (?1, 'due')", [ctx.id]).expectRows(1);
  return "ok";
}

// [render] .book
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="booking">Held for you.</p>`, {}); return;
    case "booked_before": page.html(`<p id="booking">This booking was made already.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
