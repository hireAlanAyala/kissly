import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { worker } from "kissly";

// [route] .add_photo
// match POST /photos/:id
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  return { id: req.params.id, data: sent };
}

// [prefetch] .add_photo
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { before: db.query("SELECT id FROM photos WHERE id = ?1", [ctx.id]) };
}

// [handle] .add_photo
export function handle(ctx: HandleContext, db: WriteDb) {
  const photo = ctx.packs.photo;
  if (!photo || !photo.public || !["jpg", "png", "webp"].includes(photo.kind)) return "not_a_photo";
  if (ctx.prefetched.before) return "ok"; // The same call, arriving twice.
  db.execute("INSERT INTO photos (id, photo, status) VALUES (?1, ?2, 'shrinking')", [ctx.id, photo.name]).expectRows(1);
  worker.shrink_photo(ctx.id, { photo: photo.name });
  return "ok";
}

// [render] .add_photo
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "Photo added." });
      return;
    case "not_a_photo":
      page.sig({ message: "Choose a JPEG, PNG or WebP picture." });
      return;
  }
}
