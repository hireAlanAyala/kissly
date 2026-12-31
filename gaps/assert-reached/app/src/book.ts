import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { assert } from "kissly";

// A room is booked for an hour, from 9 to 22, up to 30 days ahead, at the
// price its page showed. Nobody holds more than three bookings.
const bookings_max = 3;

// [route] .book
// match POST /bookings/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { room, day, hour, people, total_cents } = sent ?? {};
  if (typeof room !== "string" || room.length !== 32) return null;
  for (const number of [day, hour, people, total_cents]) {
    if (!Number.isSafeInteger(number)) return null;
  }
  return { id: req.params.id, data: { room, day, hour, people, total_cents } };
}

// [prefetch] .book
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    booking: db.query("SELECT id FROM bookings WHERE id = ?1", [ctx.id]),
    room: db.query("SELECT hour_cents, capacity FROM rooms WHERE id = ?1", [ctx.data.room]),
    taken: db.query("SELECT id FROM bookings WHERE room_id = ?1 AND day = ?2 AND hour = ?3",
      [ctx.data.room, ctx.data.day, ctx.data.hour]),
    mine: db.query("SELECT count(*) AS count FROM bookings WHERE visitor = ?1", [ctx.visitor]),
  };
}

// [handle] .book
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { booking, room, taken, mine } = ctx.prefetched;
  assert(mine.count <= bookings_max);
  if (booking) return "booked_before";
  if (!room) return "no_room";
  if (ctx.data.day < 1 || ctx.data.day > 30) return "day_wrong";
  if (ctx.data.hour < 9 || ctx.data.hour > 22) return "hour_wrong";
  if (ctx.data.people < 1 || ctx.data.people > room.capacity) return "too_many";
  if (ctx.data.total_cents !== room.hour_cents) return "price_changed";
  if (taken) return "taken";
  if (mine.count >= bookings_max) return "three_already";
  db.execute(`INSERT INTO bookings (id, visitor, room_id, day, hour, people, total_cents)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)`, [ctx.id, ctx.visitor, ctx.data.room, ctx.data.day,
    ctx.data.hour, ctx.data.people, ctx.data.total_cents]).expectRows(1);
  return "ok";
}

// [render] .book
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="booking">Booked.</p>`, {}); return;
    case "booked_before": page.html(`<p id="booking">This booking was made already.</p>`, {}); return;
    case "no_room": page.html(`<p id="booking">There is no such room.</p>`, {}); return;
    case "day_wrong": page.html(`<p id="booking">Book up to 30 days ahead.</p>`, {}); return;
    case "hour_wrong": page.html(`<p id="booking">We are open from 9 to 23.</p>`, {}); return;
    case "too_many": page.html(`<p id="booking">The room does not hold so many.</p>`, {}); return;
    case "price_changed": page.html(`<p id="booking">The price has changed. Look again.</p>`, {}); return;
    case "taken": page.html(`<p id="booking">That hour is taken.</p>`, {}); return;
    case "three_already": page.html(`<p id="booking">You hold three bookings already.</p>`, {}); return;
  }
}
