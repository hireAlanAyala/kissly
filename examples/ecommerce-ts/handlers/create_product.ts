import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { answer, problem_list, refuse } from "./answer.js";
import { any_problem, product_problems } from "./limits.js";

// [route] .create_product
// match POST /products
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  // The page names it: 32 lowercase hex digits (create_order.ts).
  const id = String(parsed.id || "");
  if (!/^[0-9a-f]{32}$/.test(id)) return null;
  return {
    id,
    data: {
      id,
      name: parsed.name,
      description: String(parsed.description || ""),
      price_cents: parsed.price_cents,
      inventory: parsed.inventory,
    },
  };
}

// [prefetch] .create_product
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    existing: db.query("SELECT id FROM products WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .create_product
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (any_problem(product_problems(ctx.data))) return "invalid";
  if (ctx.prefetched.existing) return "version_conflict";
  db.execute(
    "INSERT INTO products (id, name, description, price_cents, inventory, version, active) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
    [ctx.data.id, ctx.data.name, ctx.data.description, ctx.data.price_cents, ctx.data.inventory, 1, true],
  );
  return "ok";
}

// [render] .create_product
export function render(ctx: RenderContext, page: Page): void {
  const problems = product_problems(ctx.data);
  switch (ctx.status) {
    case "ok":
      // The form is empty again, for the next one.
      answer(ctx, page, {
        ...problems, name: "", description: "", price_cents: "", inventory: "", message: "Product added.",
      }, "");
      return;
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
    case "version_conflict": refuse(ctx, page, problems, "Product already exists"); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
