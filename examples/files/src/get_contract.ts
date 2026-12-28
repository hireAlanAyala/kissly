import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

// [route] .get_contract
// match GET /contracts/:id
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .get_contract
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    contract: db.query("SELECT visitor, file FROM contracts WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .get_contract
export function handle(ctx: HandleContext) {
  const { contract } = ctx.prefetched;
  if (!contract || contract.visitor !== ctx.visitor) return "not_found";
  return "ok";
}

// [render] .get_contract
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.pack(ctx.prefetched.contract.file, { download: "contract.pdf" });
      return;
    case "not_found":
      page.html(`<!DOCTYPE html><title>Not found</title><p>There is no such contract.</p>`, {});
      return;
  }
}
