import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// [route] .add_room
// match POST /rooms/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { name, hour_cents, capacity } = sent ?? {};
  if (typeof name !== "string") return null;
  if (!Number.isSafeInteger(hour_cents) || !Number.isSafeInteger(capacity)) return null;
  return { id: req.params.id, data: { name: name.replace(/[\x00-\x1f\x7f<>&]/g, " ").trim(), hour_cents, capacity } };
}

// [prefetch] .add_room
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { room: db.query("SELECT id FROM rooms WHERE id = ?1", [ctx.id]) };
}

// [handle] .add_room
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.room) return "added_before";
  const { name, hour_cents, capacity } = ctx.data;
  if (name.length < 1 || name.length > 60) return "name_wrong";
  if (hour_cents < 1 || hour_cents > 100000) return "price_wrong";
  if (capacity < 1 || capacity > 100) return "capacity_wrong";
  db.execute("INSERT INTO rooms (id, name, hour_cents, capacity) VALUES (?1, ?2, ?3, ?4)",
    [ctx.id, name, hour_cents, capacity], { rows: 1 });
  return "ok";
}

// [render] .add_room
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="room">Added.</p>`, {}); return;
    case "added_before": page.html(`<p id="room">This room was added already.</p>`, {}); return;
    case "name_wrong": page.html(`<p id="room">Give the room a name of at most 60 characters.</p>`, {}); return;
    case "price_wrong": page.html(`<p id="room">A price is from 0.01 to 1000.00.</p>`, {}); return;
    case "capacity_wrong": page.html(`<p id="room">A room holds 1 to 100 people.</p>`, {}); return;
  }
}
