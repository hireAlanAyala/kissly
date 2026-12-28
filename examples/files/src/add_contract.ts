import type { RouteRequest, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";

// [route] .add_contract
// match POST /contracts/:id
export function route(req: RouteRequest) {
  return { id: req.params.id, data: JSON.parse(req.body) };
}

// [prefetch] .add_contract
export function prefetch() {
  return {};
}

// [handle] .add_contract
export function handle(ctx: HandleContext, db: WriteDb) {
  const { file } = ctx.data;
  if (!/^\/kissly-pack\/v[0-9a-f-]+\.pdf$/.test(file)) return "not_a_pdf";
  db.execute("INSERT OR IGNORE INTO contracts (id, visitor, file) VALUES (?1, ?2, ?3)", [ctx.id, ctx.visitor, file]).expectRows("any");
  return "ok";
}

// [render] .add_contract
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "Contract added." });
      return;
    case "not_a_pdf":
      page.sig({ message: "Choose a PDF." });
      return;
  }
}
