import type { RouteRequest, RouteResult, HandleContext, WriteDb, RenderContext, Page } from "kissly";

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
export function prefetch() {
  return {};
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

// The answer sets the page's signals. It does not send the list: the page
// is live, and shows the new item by itself.

// [render] .create_item
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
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
