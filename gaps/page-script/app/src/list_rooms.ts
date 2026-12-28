import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

// The rooms and what an hour in each costs, with the form that adds one.
// The owner types pounds; `save_room` takes pence.

// [route] .list_rooms
// match GET /
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// [prefetch] .list_rooms
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { rooms: db.queryAll("SELECT id, name, hour_cents FROM rooms ORDER BY name, id LIMIT 50", []) };
}

// [handle] .list_rooms
export function handle(_ctx: HandleContext): string {
  return "ok";
}

// [render] .list_rooms
export function render(ctx: RenderContext, page: Page): void {
  const rooms = ctx.prefetched.rooms as { id: string; name: string; hour_cents: number }[];
  const rows = rooms.map((room) =>
    `<li id="room-${room.id}">${room.name}: £${(room.hour_cents / 100).toFixed(2)} an hour</li>`);
  page.html(`<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Rooms</title></head>
<body>
<script type="kissly">
sig name = "";
sig price = "";
sig message = "";
async function save() {
  await action.save_room(genId(), { name, hour_cents: Math.round(Number(price) * 100) });
}
</script>
<h1>Rooms</h1>
<form onsubmit="save()">
  <label for="name">Name</label>
  <input id="name" autocomplete="off" value="{{name}}" oninput="name = this.value">
  <label for="price">Pounds an hour</label>
  <input id="price" inputmode="decimal" value="{{price}}" oninput="price = this.value">
  <button>Save</button>
</form>
<p id="message" role="status">{{message}}</p>
<ul id="rooms">${rows.join("")}</ul>
</body>
</html>`, {});
}
