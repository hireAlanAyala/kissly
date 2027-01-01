import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "kissly";

// The photo of an item, as the answer.

// [route] .show_photo
// match GET /items/:id/photo
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .show_photo
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { kept: db.query("SELECT photo FROM photos WHERE item_id = ?1", [ctx.id]) };
}

// [handle] .show_photo
export function handle(ctx: HandleContext): string {
  if (!ctx.prefetched.kept) return "not_found";
  return "ok";
}

// [render] .show_photo
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.pack(ctx.prefetched.kept.photo, { download: "photo.txt" });
      return;
    case "not_found":
      page.sig({ message: "That item has no photo." });
      return;
  }
}
