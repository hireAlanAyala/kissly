import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// [route] .save_room
// match POST /rooms/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { name } = sent ?? {};
  const text = String(name ?? "").replace(/[\x00-\x1f\x7f]/g, " ").trim();
  return { id: req.params.id, data: { name: text } };
}

// [prefetch] .save_room
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { room: db.query("SELECT id FROM rooms WHERE id = ?1", [ctx.id]) };
}

// [handle] .save_room
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.room) return "saved_before";
  if (ctx.data.name === "" || ctx.data.name.length > 60) return "name_wrong";
  db.execute("INSERT INTO rooms (id, name) VALUES (?1, ?2)", [ctx.id, ctx.data.name], { rows: 1 });
  return "ok";
}

// [render] .save_room
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="saved">Saved.</p>`, {}); return;
    case "saved_before": page.html(`<p id="saved">This room was saved already.</p>`, {}); return;
    case "name_wrong": page.html(`<p id="saved">Give the room a name of at most 60 characters.</p>`, {}); return;
  }
}
