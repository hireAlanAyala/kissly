import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { packDelete } from "kissly";

// [route] .remove_contract
// match DELETE /contracts/:id
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .remove_contract
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    contract: db.query("SELECT visitor, file FROM contracts WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .remove_contract
export function handle(ctx: HandleContext, db: WriteDb) {
  const { contract } = ctx.prefetched;
  if (!contract || contract.visitor !== ctx.visitor) return "not_found";
  db.execute("DELETE FROM contracts WHERE id = ?1", [ctx.id], { rows: 1 });
  packDelete(contract.file, {});
  return "ok";
}

// [render] .remove_contract
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "Contract removed." });
      return;
    case "not_found":
      page.sig({ message: "There is no such contract." });
      return;
  }
}
