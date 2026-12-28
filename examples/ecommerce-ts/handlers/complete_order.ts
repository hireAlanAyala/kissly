import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { assert, worker } from "tigerweb-node";
import { answer, problem_list, refuse } from "./answer.js";
import { any_problem, email_problem, order_products_max } from "./limits.js";
import { price } from "./money.js";

// An order may be completed with no email: none is sent then.
function problems_of(completion: any) {
  return { email_error: email_problem(completion.email) };
}

// [route] .complete_order
// match POST /orders/:id/complete
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  // The page's buttons send it; no person types it.
  const result = String(parsed.result || "");
  if (result !== "confirmed" && result !== "failed") return null;
  return {
    id: req.params.id,
    data: { result, email: String(parsed.email || "") },
  };
}

// Only whoever placed the order may act on it: the same browser, or
// the same user signed in on another (get_order.ts). Anyone else is
// told it does not exist, as for an id no order has. One line more than
// an order may hold is asked for, as in cancel_order.ts.

// [prefetch] .complete_order
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    order: db.query("SELECT id, total_cents, status, payment_status FROM orders WHERE id = ?1 AND (visitor = ?2 OR user_id = ?3)", [ctx.id, ctx.visitor, ctx.user]),
    items: db.queryAll("SELECT product_id, quantity FROM order_items WHERE order_id = ?1 LIMIT 11", [ctx.id]),
  };
}

// [handle] .complete_order
export function handle(ctx: HandleContext, db: WriteDb): string {
  const order = ctx.prefetched.order;
  if (!order) return "not_found";
  if (order.status !== "pending") return "order_not_pending";
  if (any_problem(problems_of(ctx.data))) return "invalid";
  if (ctx.data.result === "confirmed" && order.payment_status !== "paid") return "not_paid";
  // The shop has no refunds: an order fails, as it is cancelled
  // (cancel_order.ts), only when no charge has gone through, and none
  // still may.
  if (ctx.data.result === "failed") {
    if (order.payment_status === "paid") return "order_paid";
    if (order.payment_status === "charging") return "payment_charging";
    if (order.payment_status === "unknown") return "payment_unknown";
  }
  db.execute(
    "UPDATE orders SET status = ?2 WHERE id = ?1",
    [ctx.id, ctx.data.result],
  ).expectRows(1);
  if (ctx.data.result === "failed") {
    assert(ctx.prefetched.items.length <= order_products_max);
    // Its stock goes back, as a cancelled order's does (cancel_order.ts).
    for (const item of ctx.prefetched.items) {
      db.execute(
        "UPDATE products SET inventory = inventory + ?2, version = version + 1 WHERE id = ?1",
        [item.product_id, item.quantity],
      ).expectRows("any");
    }
  }
  // A confirmed order with somewhere to write to gets its email
  // (send_order_email.ts), which is `sending` until the worker's
  // action records how it went.
  if (ctx.data.result === "confirmed" && ctx.data.email) {
    db.execute("UPDATE orders SET email_status = 'sending' WHERE id = ?1", [ctx.id]).expectRows(1);
    worker.send_order_email(ctx.id, { email: ctx.data.email });
  }
  return "ok";
}

// [render] .complete_order
export function render(ctx: RenderContext, page: Page): void {
  const problems = problems_of(ctx.data);
  switch (ctx.status) {
    case "ok": {
      // The row was read before the write, and holds the old status: the
      // new one is the one asked for.
      const o = ctx.prefetched.order;
      answer(ctx, page, { ...problems, message: `The order is ${ctx.data.result}` },
        `<div class="card">Order ${o.id.slice(0, 8)}... &mdash; ${ctx.data.result} &mdash; ${price(o.total_cents)}</div>`); return;
    }
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
    case "not_found": refuse(ctx, page, problems, "Order not found"); return;
    case "order_not_pending": refuse(ctx, page, problems, "Order is not pending"); return;
    case "not_paid": refuse(ctx, page, problems, "The order is not paid, and cannot be confirmed"); return;
    case "order_paid": refuse(ctx, page, problems, "The order is paid, and cannot fail"); return;
    case "payment_charging": refuse(ctx, page, problems, "The payment is being taken: try again in a moment"); return;
    case "payment_unknown": refuse(ctx, page, problems, "It is not known whether the payment went through: try the payment again first"); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
