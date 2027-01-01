// An action with a bug that ends the process, in its handle: the kit asks
// what becomes of its request, of the ones beside it, and of the process
// that is started after. It is asked only of a served process.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

// [route] .end_process
// match POST /end
export function route(req: RouteRequest): RouteResult | null {
  let text: unknown;
  try {
    text = JSON.parse(req.body).text;
  } catch {
    return null;
  }
  if (typeof text !== "string") return null;
  return { data: { text } };
}

// [prefetch] .end_process
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", []),
  };
}

// [handle] .end_process
export function handle(ctx: HandleContext, db: WriteDb): string {
  process.exit(70);
  return "ok";
}

// [render] .end_process
export function render(ctx: RenderContext, page: Page): void {
  page.html("<p>The process did not end.</p>", {});
}
