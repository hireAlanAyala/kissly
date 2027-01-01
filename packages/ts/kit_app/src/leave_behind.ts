// An action that tries to leave its request's text on something it was
// given, for the next request to find: the kit asks whether a later answer
// holds an earlier request's text. Nobody should write this. Here the
// adapter refuses it where the text is put.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

/** What a request can name to leave its text on. */
const places = ["handle", "render", "random"];

/** What was on `given` before, and this request's text put there. */
function leave(given: any, text: string): unknown {
  const before = given.left;
  given.left = text;
  return before;
}

// [route] .leave_behind
// match POST /leave
export function route(req: RouteRequest): RouteResult | null {
  let on: unknown;
  let text: unknown;
  try {
    const body = JSON.parse(req.body);
    on = body.on;
    text = body.text;
  } catch {
    return null;
  }
  if (typeof on !== "string" || !places.includes(on)) return null;
  if (typeof text !== "string") return null;
  return { data: { on, text } };
}

// [prefetch] .leave_behind
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", []),
  };
}

// [handle] .leave_behind
export function handle(ctx: HandleContext, db: WriteDb): string {
  const on = ctx.data.on;
  if (on === "render") return "ok";
  const before = leave(on === "handle" ? ctx : ctx.random, ctx.data.text);
  if (typeof before !== "string") return "ok";
  // What was found goes out with the answer, as a save.
  db.execute(
    "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
    [ctx.random.id("found"), ctx.visitor, before, false, null, ctx.now],
    {},
  );
  return "ok";
}

// [render] .leave_behind
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": {
      const before = ctx.data.on === "render" ? leave(ctx, ctx.data.text) : undefined;
      if (typeof before === "string") page.sig({ found: before });
      else page.html("<p>Nothing was found.</p>", {});
      return;
    }
  }
  throw new Error("unreachable: " + ctx.status);
}
