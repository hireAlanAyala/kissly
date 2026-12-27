import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";
import { answer, problem_list, refuse } from "./answer.js";
import { any_problem, image_url_json_max, product_problems } from "./limits.js";

function problems_of(edit: any) {
  const image_url_error = Buffer.byteLength(JSON.stringify(edit.image_url)) > image_url_json_max
    ? "The address of the image is too long." : "";
  return { ...product_problems(edit), image_url_error };
}

// [route] .update_product
// match PUT /products/:id
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  return {
    id: req.params.id,
    data: {
      name: parsed.name,
      description: String(parsed.description || ""),
      price_cents: parsed.price_cents,
      inventory: parsed.inventory,
      version: Number(parsed.version ?? 1),
      image_url: String(parsed.image_url || ""),
    },
  };
}

// [prefetch] .update_product
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    product: db.query("SELECT id, name, description, price_cents, inventory, version, active FROM products WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .update_product
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.product) return "not_found";
  // An edit does not bring a deleted product back.
  if (!ctx.prefetched.product.active) return "not_found";
  if (any_problem(problems_of(ctx.data))) return "invalid";
  if (ctx.data.version !== ctx.prefetched.product.version) return "version_conflict";
  // An edit sets the values the user saw and changed, so these writes
  // are absolute, guarded by the version: an edit made on an older page
  // was refused just above.
  db.execute(
    "UPDATE products SET name = ?2, description = ?3, price_cents = ?4, inventory = ?5, version = ?6 WHERE id = ?1",
    [ctx.id, ctx.data.name, ctx.data.description, ctx.data.price_cents, ctx.data.inventory, (ctx.prefetched.product.version as number) + 1],
  ).expectRows(1);
  // A new image is made into a thumbnail afterwards (process_image.ts).
  // The product names the image it asks for: the worker's action
  // records the thumbnail only of that one, so an edit that gives
  // another image before the first is done is not undone by it.
  if (ctx.data.image_url) {
    db.execute("UPDATE products SET image_url = ?2, image_status = 'processing' WHERE id = ?1",
      [ctx.id, ctx.data.image_url]).expectRows(1);
    worker.process_image(ctx.id, { url: ctx.data.image_url });
  }
  return "ok";
}

// [render] .update_product
export function render(ctx: RenderContext, page: Page): void {
  const problems = problems_of(ctx.data);
  switch (ctx.status) {
    case "ok": answer(ctx, page, { ...problems, message: "Updated" }, '<div class="product">Updated</div>'); return;
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
    case "not_found": refuse(ctx, page, problems, "Product not found"); return;
    case "version_conflict": refuse(ctx, page, problems, "Version conflict"); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
