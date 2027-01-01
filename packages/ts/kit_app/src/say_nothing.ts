// An action that says nothing in the lifecycle its request names: the kit
// asks what an adapter answers when a route, a handle or a render does
// not say what happens next. Asked of anything else, it says everything.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

const silences = ["route", "handle", "status", "render", "none"];

// [route] .say_nothing
// match POST /silent
export function route(req: RouteRequest): RouteResult | null {
  let at: unknown;
  let text: unknown;
  try {
    const body = JSON.parse(req.body);
    at = body.at;
    text = body.text;
  } catch {
    return null;
  }
  if (typeof at !== "string" || !silences.includes(at)) return null;
  if (typeof text !== "string") return null;
  // A path through a route with no return.
  if (at === "route") return undefined as unknown as RouteResult;
  return { data: { at, text } };
}

// [prefetch] .say_nothing
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", []),
  };
}

// [handle] .say_nothing
export function handle(ctx: HandleContext, db: WriteDb): string {
  // Asked to save before it says nothing: nothing of it may be saved.
  db.execute(
    "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
    [ctx.random.id("note"), ctx.visitor, ctx.data.text, false, null, ctx.now],
    {},
  );
  // No path through this handle ends with no status, and none gives back
  // a status of no characters: the build refuses both, which the kit sees
  // by writing them here (`refused` in adapter.json).
  return "ok";
}

// [render] .say_nothing
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      // A branch of a render that writes nothing on its page.
      if (ctx.data.at === "render") return;
      page.html("<p>" + ctx.data.text + "</p>", {});
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
