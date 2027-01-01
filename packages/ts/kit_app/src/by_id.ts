// An action whose route returns, as its id, whatever text its request
// holds: the kit asks what an adapter does with an id that is not one.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

// [route] .by_id
// match POST /by-id
export function route(req: RouteRequest): RouteResult | null {
  let id: unknown;
  try {
    id = JSON.parse(req.body).id;
  } catch {
    return null;
  }
  if (typeof id !== "string") return null;
  return { id };
}

// [prefetch] .by_id
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    item: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .by_id
export function handle(ctx: HandleContext, db: WriteDb): string {
  return "ok";
}

// [render] .by_id
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.sig({ id: ctx.id });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
