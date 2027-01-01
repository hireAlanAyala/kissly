import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// An item's photo: a file the page packed, whose name is kept in a row.

// [route] .keep_photo
// match POST /items/:id/photo
export function route(req: RouteRequest): RouteResult | null {
  let photo = "";
  try {
    const sent = JSON.parse(req.body);
    if (typeof sent.photo === "string") photo = sent.photo;
  } catch {
    return null;
  }
  return { id: req.params.id, data: { photo } };
}

// [prefetch] .keep_photo
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { kept: db.query("SELECT photo FROM photos WHERE item_id = ?1", [ctx.id]) };
}

// [handle] .keep_photo
export function handle(ctx: HandleContext, db: WriteDb): string {
  const photo = ctx.packs.photo;
  if (!photo || photo.public) return "not_a_photo";
  if (ctx.prefetched.kept) return "ok";
  db.execute("INSERT INTO photos (item_id, photo) VALUES (?1, ?2)", [ctx.id, photo.name], {});
  return "ok";
}

// [render] .keep_photo
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "The photo is kept." });
      return;
    case "not_a_photo":
      page.sig({ message: "That is not a photo." });
      return;
  }
}
