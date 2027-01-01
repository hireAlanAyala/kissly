import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// What the form in list_rooms.ts calls: `action.save_room(genId(), { name, hour_cents })`.

// [route] .save_room
// match POST /rooms/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { name, hour_cents } = sent ?? {};
  const text = String(name ?? "").replace(/[\x00-\x1f\x7f<>&"']/g, " ").trim();
  return { id: req.params.id, data: { name: text, hour_cents } };
}

// [prefetch] .save_room
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { room: db.query("SELECT id FROM rooms WHERE id = ?1", [ctx.id]) };
}

// [handle] .save_room
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.room) return "saved_before";
  if (ctx.data.name === "" || ctx.data.name.length > 60) return "name_wrong";
  const cents = ctx.data.hour_cents;
  if (!Number.isInteger(cents) || cents < 1 || cents > 100000) return "price_wrong";
  db.execute("INSERT INTO rooms (id, name, hour_cents) VALUES (?1, ?2, ?3)",
    [ctx.id, ctx.data.name, cents], { rows: 1 });
  return "ok";
}

// [render] .save_room
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.sig({ name: "", price: "", message: `Saved ${ctx.data.name}.` }); return;
    case "saved_before": page.sig({ message: "This room was saved already." }); return;
    case "name_wrong": page.sig({ message: "Give the room a name of at most 60 characters." }); return;
    case "price_wrong": page.sig({ message: "A price is from 0.01 to 1000.00 pounds." }); return;
  }
}
