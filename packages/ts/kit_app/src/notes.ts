// The visitor's notes: a new one, refused when there are too many.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

/** The most notes a visitor keeps. */
const notes_max = 3;
/** The longest name, in bytes: a longer one is no request. */
const name_max = 100;

// [route] .add_note
// match POST /notes
// query pinned
export function route(req: RouteRequest): RouteResult | null {
  let name: unknown;
  try {
    name = JSON.parse(req.body).name;
  } catch {
    return null;
  }
  if (typeof name !== "string") return null;
  if (new TextEncoder().encode(name).length > name_max) return null;
  return { data: { name, pinned: req.params.pinned !== undefined } };
}

// [prefetch] .add_note
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    // One more than may be kept is read, to tell a full list by: the
    // build has a list's LIMIT written out, so it is notes_max + 1 here.
    notes: db.queryAll(
      "SELECT id, name FROM notes WHERE visitor = ?1 ORDER BY added_at LIMIT 4",
      [ctx.visitor],
    ),
  };
}

// [handle] .add_note
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.data.name.length === 0) return "name_missing";
  if (ctx.prefetched.notes.length >= notes_max) return "too_many";
  db.execute(
    "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
    [ctx.random.id("note"), ctx.visitor, ctx.data.name, ctx.data.pinned, null, ctx.now],
    {},
  );
  return "ok";
}

// [render] .add_note
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.html("<li>New</li>", { append: "#notes" });
      page.sig({ message: ctx.data.name, kept: ctx.prefetched.notes.length + 1 });
      return;
    case "name_missing":
      page.sig({ message: "A note needs a name." });
      return;
    case "too_many":
      page.sig({ message: "There is no room for another note." });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
