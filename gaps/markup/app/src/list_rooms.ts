import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

function escape(text: string): string {
  return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;").replace(/'/g, "&#39;");
}

// [route] .list_rooms
// match GET /
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// [prefetch] .list_rooms
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { rooms: db.queryAll("SELECT id, name FROM rooms ORDER BY name, id LIMIT 50", []) };
}

// [handle] .list_rooms
export function handle(_ctx: HandleContext): string {
  return "ok";
}

// [render] .list_rooms
export function render(ctx: RenderContext, page: Page): void {
  const rooms = ctx.prefetched.rooms as { id: string; name: string }[];
  const rows = rooms.map((room) => `<li id="room-${room.id}">${escape(room.name)}</li>`);
  page.html(`<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Rooms</title></head>
<body><h1>Rooms</h1><ul id="rooms">${rows.join("")}</ul></body>
</html>`, {});
}
