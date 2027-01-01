import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "kissly";
import { worker } from "kissly";

// An item's votes are counted by a worker (count_votes.ts).

// [route] .tally_item
// match POST /items/:id/tally
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .tally_item
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { item: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]) };
}

// [handle] .tally_item
export function handle(ctx: HandleContext): string {
  if (!ctx.prefetched.item) return "not_found";
  worker.count_votes(ctx.id, { name: ctx.prefetched.item.name });
  return "ok";
}

// [render] .tally_item
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: `Counting the votes for ${ctx.prefetched.item.name}.` });
      return;
    case "not_found":
      page.sig({ message: "That item is not there any more." });
      return;
  }
}
