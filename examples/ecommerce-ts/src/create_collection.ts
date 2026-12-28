import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { answer, problem_list, refuse } from "./answer.js";
import { any_problem, name_problem } from "./limits.js";

function problems_of(collection: any) {
  return { collection_name_error: name_problem(collection.name) };
}

// [route] .create_collection
// match POST /collections
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  // The page names it: 32 lowercase hex digits (create_order.ts).
  const id = String(parsed.id || "");
  if (!/^[0-9a-f]{32}$/.test(id)) return null;
  return { id, data: { id, name: parsed.name } };
}

// [prefetch] .create_collection
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    existing: db.query("SELECT id FROM collections WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .create_collection
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (any_problem(problems_of(ctx.data))) return "invalid";
  if (ctx.prefetched.existing) return "version_conflict";
  db.execute(
    "INSERT INTO collections (id, name, active) VALUES (?1, ?2, ?3)",
    [ctx.data.id, ctx.data.name, true],
  );
  return "ok";
}

// [render] .create_collection
export function render(ctx: RenderContext, page: Page): void {
  const problems = problems_of(ctx.data);
  switch (ctx.status) {
    case "ok":
      answer(ctx, page, { ...problems, collection_name: "", message: "Collection added." }, "<div>Created</div>"); return;
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
    case "version_conflict": refuse(ctx, page, problems, "Collection already exists"); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
