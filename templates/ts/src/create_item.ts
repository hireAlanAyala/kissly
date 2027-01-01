import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { item_list } from "./list_items.js";

// What the form in list_items.ts calls: `action.create_item(genId(), { name })`.
// The page makes the item's id, so the same call arriving twice adds one item.

// [route] .create_item
// match POST /items/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { name } = sent ?? {};
  // Pasted text can carry a control character, which no page may hold.
  const text = String(name ?? "").replace(/[\x00-\x1f\x7f]/g, " ").trim();
  return { id: req.params.id, data: { name: text } };
}

// [prefetch] .create_item
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    existing: db.query("SELECT id FROM items WHERE id = ?1", [ctx.id]),
    items: db.queryAll("SELECT id, name FROM items ORDER BY created_at DESC, id LIMIT 50", []),
  };
}

// What a person can get wrong is a status of its own, which `render` puts
// in words. The schema holds the same rule for every other write.

// [handle] .create_item
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.data.name === "") return "name_missing";
  if (ctx.data.name.length > 100) return "name_too_long";
  db.execute(
    "INSERT OR IGNORE INTO items (id, name, created_at) VALUES (?1, ?2, ?3)",
    [ctx.id, ctx.data.name, ctx.now],
    { rows: "any" },
  );
  return "ok";
}

// The answer sends back what changed: the list, put in place by its id, and
// the page's signals. The rows were read before the write, so an item that is
// new is added to them here.

// [render] .create_item
export function render(ctx: RenderContext, page: Page): void {
  const { existing, items } = ctx.prefetched;
  switch (ctx.status) {
    case "ok":
      page.html(item_list(existing ? items : [{ id: ctx.id, name: ctx.data.name }, ...items]), {});
      page.sig({ name: "", message: `Added ${ctx.data.name}.` });
      return;
    case "name_missing":
      page.sig({ message: "Give the item a name." });
      return;
    case "name_too_long":
      page.sig({ message: "A name is at most 100 characters." });
      return;
  }
}
