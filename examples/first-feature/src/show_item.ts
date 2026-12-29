import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

// One item, and the button that votes for it.

// [route] .show_item
// match GET /items/:id
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .show_item
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    item: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]),
    votes: db.query("SELECT count(*) AS count FROM votes WHERE item_id = ?1", [ctx.id]),
  };
}

// [handle] .show_item
export function handle(ctx: HandleContext): string {
  return ctx.prefetched.item ? "ok" : "not_found";
}

// [render] .show_item
export function render(ctx: RenderContext, page: Page): void {
  const { item, votes } = ctx.prefetched;
  switch (ctx.status) {
    case "ok":
      page.html(`<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>${item.name}</title></head>
<body>
<script type="kissly">
sig message = "";
async function vote(button) {
  await action.add_vote(button.dataset.id, {});
}
</script>
<h1>${item.name}</h1>
<p id="votes">Votes: ${votes.count}</p>
<button data-id="${ctx.id}" onclick="vote(this)">Vote</button>
<p id="message" role="status">{{message}}</p>
</body>
</html>`, {});
      return;
    case "not_found":
      page.html(`<!DOCTYPE html><title>Not found</title><p>That item is not there.</p>`, {});
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
