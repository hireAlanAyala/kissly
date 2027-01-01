// An action that makes as much of one thing as its request says: writes,
// a value, a page, items. The kit asks for each exactly at its limit,
// where it is carried, and one past it, where the adapter refuses it.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

/** What a request can name. */
const whats = ["writes", "value", "page", "items"];
/** The most a request may ask for: above every limit there is. */
const n_max = 1_000_000;

// [route] .at_limit
// match POST /limit
export function route(req: RouteRequest): RouteResult | null {
  let what: unknown;
  let text: unknown;
  let n: number;
  try {
    const body = JSON.parse(req.body);
    what = body.what;
    text = body.text;
    n = Number(body.n);
  } catch {
    return null;
  }
  if (typeof what !== "string" || !whats.includes(what)) return null;
  if (typeof text !== "string") return null;
  if (!Number.isInteger(n) || n < 0 || n > n_max) return null;
  return { data: { what, n, text } };
}

// [prefetch] .at_limit
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", []),
  };
}

// [handle] .at_limit
export function handle(ctx: HandleContext, db: WriteDb): string {
  const writes = ctx.data.what === "writes" ? ctx.data.n : ctx.data.what === "value" ? 1 : 0;
  // One value of n bytes, or the request's text in each of n writes.
  const name = ctx.data.what === "value" ? "v".repeat(ctx.data.n) : ctx.data.text;
  for (let index = 0; index < writes; index += 1) {
    db.execute(
      "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
      [ctx.random.id("note " + index), ctx.visitor, name, false, null, ctx.now],
      {},
    );
  }
  return "ok";
}

// [render] .at_limit
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      if (ctx.data.what === "page") {
        page.html("p".repeat(ctx.data.n), {});
      } else if (ctx.data.what === "items") {
        for (let index = 0; index < ctx.data.n; index += 1) {
          page.html("<li>" + ctx.data.text + "</li>", { append: "#list" });
        }
      } else {
        page.html("<p>Done.</p>", {});
      }
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
