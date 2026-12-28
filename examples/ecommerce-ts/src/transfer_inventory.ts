import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { answer, problem_list, refuse } from "./answer.js";
import { any_problem } from "./limits.js";

function problems_of(transfer: any) {
  const whole = Number.isSafeInteger(transfer.quantity) && transfer.quantity > 0;
  return { quantity_error: whole ? "" : "A quantity is a whole number, 1 or more." };
}

// [route] .transfer_inventory
// match POST /products/:id/transfer-inventory/:sub_id
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  return {
    id: req.params.id,
    data: { target_id: req.params.sub_id, quantity: parsed.quantity },
  };
}

// [prefetch] .transfer_inventory
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    source: db.query("SELECT id, name, description, price_cents, inventory, version, active FROM products WHERE id = ?1", [ctx.id]),
    target: db.query("SELECT id, name, description, price_cents, inventory, version, active FROM products WHERE id = ?1", [ctx.data.target_id]),
  };
}

// [handle] .transfer_inventory
export function handle(ctx: HandleContext, db: WriteDb): string {
  const source = ctx.prefetched.source;
  const target = ctx.prefetched.target;
  if (!source || !target) return "not_found";
  if (!source.active || !target.active) return "not_found";
  if (any_problem(problems_of(ctx.data))) return "invalid";
  const qty = ctx.data.quantity as number;
  // What a user can cause is answered here, from the row prefetched:
  // the source has too little.
  if (source.inventory < qty) return "insufficient_inventory";
  // The writes are relative: each says what changes, not the value
  // computed from the row read. The row is current (one mutation runs
  // at a time), so both give the same result here; written so, the
  // write stays right if this handler's check is ever wrong, and the
  // schema's `product_inventory_not_negative` refuses a source taken
  // below zero, rolling the whole transfer back.
  db.execute(
    "UPDATE products SET inventory = inventory - ?2, version = version + 1 WHERE id = ?1",
    [ctx.id, qty],
  ).expectRows(1);
  db.execute(
    "UPDATE products SET inventory = inventory + ?2, version = version + 1 WHERE id = ?1",
    [ctx.data.target_id, qty],
  ).expectRows(1);
  return "ok";
}

// [render] .transfer_inventory
export function render(ctx: RenderContext, page: Page): void {
  const problems = problems_of(ctx.data);
  switch (ctx.status) {
    case "ok": answer(ctx, page, { ...problems, message: "Transferred" }, "<div>Transferred</div>"); return;
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
    case "not_found": refuse(ctx, page, problems, "Product not found"); return;
    case "insufficient_inventory": refuse(ctx, page, problems, "Insufficient inventory"); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
