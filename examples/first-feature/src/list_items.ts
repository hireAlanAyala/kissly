import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

// The page: a form that adds an item, and the items.

// [route] .list_items
// match GET /
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// [prefetch] .list_items
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    items: db.queryAll("SELECT id, name FROM items ORDER BY created_at DESC, id LIMIT 50", []),
  };
}

// [handle] .list_items
export function handle(_ctx: HandleContext): string {
  return "ok";
}

/** The items as the page shows them. `create_item` sends them back so too. */
export function item_list(items: { id: string; name: string }[]): string {
  const rows = items.map((item) => `<li id="item-${item.id}"><a href="/items/${item.id}">${item.name}</a></li>`);
  return `<ul id="items">${rows.join("") || `<li id="empty">No items yet.</li>`}</ul>`;
}

// [render] .list_items
export function render(ctx: RenderContext, page: Page): void {
  page.html(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Items</title>
<style>
body { font: 1rem/1.5 system-ui, sans-serif; max-width: 36rem; margin: 2rem auto; padding: 0 1rem; }
input, button { font: inherit; padding: 0.3rem 0.6rem; }
</style>
</head>
<body>
<script type="kissly">
sig name = "";
sig message = "";
async function add() {
  await action.create_item(genId(), { name });
}
</script>
<h1>Items</h1>
<form onsubmit="add()">
  <label for="name">Name</label>
  <input id="name" autocomplete="off" value="{{name}}" oninput="name = this.value">
  <button>Add</button>
</form>
<p id="message" role="status">{{message}}</p>
${item_list(ctx.prefetched.items)}
</body>
</html>`, {});
}
