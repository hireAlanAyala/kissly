// An action that throws in the phase its request names: the kit asks what
// a process answers after it.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

const phases = ["route", "prefetch", "handle", "render"];

/** A helper that fails, and a phase that does not settle it: the request
 *  fails as thrown, which is what the kit asks about. */
function fail(phase: string): never {
  throw new Error("thrown on purpose in " + phase);
}

// [route] .throw_at
// match POST /throw
export function route(req: RouteRequest): RouteResult | null {
  let at: unknown;
  try {
    at = JSON.parse(req.body).at;
  } catch {
    return null;
  }
  if (typeof at !== "string" || !phases.includes(at)) return null;
  if (at === "route") fail("route");
  return { data: { at } };
}

// [prefetch] .throw_at
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  if (ctx.data.at === "prefetch") fail("prefetch");
  return {
    first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", []),
  };
}

// [handle] .throw_at
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.data.at === "handle") fail("handle");
  return "ok";
}

// [render] .throw_at
export function render(ctx: RenderContext, page: Page): void {
  if (ctx.data.at === "render") fail("render");
  page.html("<p>Nothing was thrown.</p>", {});
}
