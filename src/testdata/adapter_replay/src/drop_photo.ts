import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { packDelete } from "kissly";

// An item's photo is removed: its row, and the file the row names.

// [route] .drop_photo
// match POST /items/:id/photo/drop
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .drop_photo
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { kept: db.query("SELECT photo FROM photos WHERE item_id = ?1", [ctx.id]) };
}

// [handle] .drop_photo
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { kept } = ctx.prefetched;
  if (!kept) return "not_found";
  db.execute("DELETE FROM photos WHERE item_id = ?1", [ctx.id], { rows: 1 });
  packDelete(kept.photo, {});
  return "ok";
}

// [render] .drop_photo
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "The photo is removed." });
      return;
    case "not_found":
      page.sig({ message: "That item has no photo." });
      return;
  }
}
