import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "kissly";

// What this visitor voted for, at most as many as asked for.

// [route] .my_votes
// match GET /votes
// query most
export function route(req: RouteRequest): RouteResult | null {
  const most = req.params.most || "5";
  if (!/^[1-5]$/.test(most)) return null;
  return { data: { most: Number(most) } };
}

// [prefetch] .my_votes
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    votes: db.queryAll(
      "SELECT item_id FROM votes WHERE visitor = ?1 ORDER BY item_id LIMIT 5",
      [ctx.visitor],
    ),
  };
}

// [handle] .my_votes
export function handle(ctx: HandleContext): string {
  if (ctx.prefetched.votes.length === 0) return "none";
  return "ok";
}

// [render] .my_votes
export function render(ctx: RenderContext, page: Page): void {
  const count = ctx.prefetched.votes.length;
  const first = count > 0 ? ctx.prefetched.votes[0].item_id : "";
  page.html(`<div id="votes"><script type="kissly">
sig votes_first = ${first};
sig votes_any = ${count > 0};
sig votes_count = ${count};
</script><p>{{votes_first}}</p><p>{{votes_count}}</p></div>`, {});
  page.run("votesFrom(action, call)", { action: ctx.action, call: ctx.call });
  switch (ctx.status) {
    case "ok": {
      const votes = ctx.prefetched.votes.slice(0, ctx.data.most);
      page.run("votesShow(votes, last)", { votes: votes.length, last: votes[votes.length - 1].item_id });
      return;
    }
    case "none":
      page.run("votesShow(votes, last)", { votes: 0, last: null });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
