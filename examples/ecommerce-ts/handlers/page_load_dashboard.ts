import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";
import { price } from "./money.js";

// [route] .page_load_dashboard
// match GET /
// live
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// Live: what the forms add shows by itself, here and on every other home
// page that is open. Only the orders of whoever asks (get_order.ts).

// [prefetch] .page_load_dashboard
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    products: db.queryAll("SELECT id, name, price_cents, inventory, version FROM products WHERE active = 1 ORDER BY id LIMIT ?1", [50]),
    collections: db.queryAll("SELECT id, name, active FROM collections WHERE active = 1 ORDER BY id LIMIT ?1", [50]),
    orders: db.queryAll("SELECT id, total_cents, items_len, status, timeout_at, payment_ref FROM orders WHERE visitor = ?1 OR user_id = ?2 ORDER BY id LIMIT ?3", [ctx.visitor, ctx.user, 50]),
  };
}

// [handle] .page_load_dashboard
export function handle(_ctx: HandleContext): string {
  return "ok";
}

// [render] .page_load_dashboard
export function render(ctx: RenderContext, page: Page): void {
  const products = (ctx.prefetched.products || []) as any[];
  const collections = (ctx.prefetched.collections || []) as any[];
  const orders = (ctx.prefetched.orders || []) as any[];

  page.html(`<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<title>Tiger Web</title>
<style>
* { box-sizing: border-box; margin: 0; padding: 0; }
body { font-family: system-ui, sans-serif; background: #f5f5f5; color: #333; padding: 20px; }
h1 { margin-bottom: 16px; font-size: 22px; }
h2 { margin: 20px 0 8px; font-size: 16px; border-bottom: 1px solid #ccc; padding-bottom: 4px; }
.card { background: #fff; border: 1px solid #ddd; border-radius: 4px; padding: 12px; margin: 8px 0; }
.card .meta { font-size: 12px; color: #888; }
.error { color: #f44; }
form { display: grid; grid-template-columns: auto 1fr; gap: 4px 8px; margin: 8px 0; }
form .error, form button { grid-column: 2; justify-self: start; }
.cols { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; }
</style>
</head>
<body>
<script type="kissly">
sig name = "";
sig name_error = "";
sig description = "";
sig description_error = "";
sig price_cents = "";
sig price_error = "";
sig inventory = "";
sig inventory_error = "";
sig collection_name = "";
sig collection_name_error = "";
sig message = "";
// What was typed as a number; nothing, or not a number, is sent as null.
function number(typed) { return typed.trim() === "" ? null : Number(typed); }
async function add_product() {
  await action.create_product(null, {
    id: genId(), name, description, price_cents: number(price_cents), inventory: number(inventory),
  });
}
async function add_collection() {
  await action.create_collection(null, { id: genId(), name: collection_name });
}
</script>
<h1>Tiger Web</h1>
<p id="message" role="status">{{message}}</p>
<div class="cols">
<div>
<section>
<h2>Products</h2>
<form id="add-product" onsubmit="add_product()">
  <label for="name">Name</label>
  <input id="name" autocomplete="off" value="{{name}}" oninput="name = this.value">
  <p id="name-error" class="error" role="alert">{{name_error}}</p>
  <label for="description">Description</label>
  <input id="description" autocomplete="off" value="{{description}}" oninput="description = this.value">
  <p id="description-error" class="error" role="alert">{{description_error}}</p>
  <label for="price">Price, in cents</label>
  <input id="price" inputmode="numeric" autocomplete="off" value="{{price_cents}}" oninput="price_cents = this.value">
  <p id="price-error" class="error" role="alert">{{price_error}}</p>
  <label for="inventory">Stock</label>
  <input id="inventory" inputmode="numeric" autocomplete="off" value="{{inventory}}" oninput="inventory = this.value">
  <p id="inventory-error" class="error" role="alert">{{inventory_error}}</p>
  <button>Add product</button>
</form>
${products.length === 0 ? '<div class="card">No products</div>' :
  products.map(p =>
    `<div class="card" id="product-${p.id}"><strong>${p.name}</strong> &mdash; ${price(p.price_cents)} &mdash; inv: ${p.inventory} &mdash; v${p.version}<div class="meta">${p.id}</div></div>`
  ).join("\n")}
</section>
</div>
<div>
<section>
<h2>Collections</h2>
<form id="add-collection" onsubmit="add_collection()">
  <label for="collection-name">Name</label>
  <input id="collection-name" autocomplete="off" value="{{collection_name}}" oninput="collection_name = this.value">
  <p id="collection-name-error" class="error" role="alert">{{collection_name_error}}</p>
  <button>Add collection</button>
</form>
${collections.length === 0 ? '<div class="card">No collections</div>' :
  collections.map((c: any) =>
    `<div class="card" id="collection-${c.id}"><strong>${c.name}</strong><div class="meta">${c.id}</div></div>`
  ).join("\n")}
</section>
<section>
<h2>Orders</h2>
${orders.length === 0 ? '<div class="card">No orders</div>' :
  orders.map((o: any) =>
    `<div class="card" id="order-${o.id}">Order <a href="/orders/${o.id}"><strong>${o.id.slice(0, 8)}...</strong></a> &mdash; ${o.status} &mdash; ${price(o.total_cents)} &mdash; ${o.items_len} items</div>`
  ).join("\n")}
</section>
</div>
</div>
</body>
</html>`, {});
}
