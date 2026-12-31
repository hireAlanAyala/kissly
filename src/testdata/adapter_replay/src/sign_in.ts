import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "kissly";

// Signs in as whom the body names, and says who was signed in and how many
// items there were by then. No password: it is a test's.

// [route] .sign_in
// match POST /sign-in
export function route(req: RouteRequest): RouteResult | null {
  const account = accountRead(req.body);
  if (account === null || !/^[0-9a-f]{32}$/.test(account) || /^0+$/.test(account)) return null;
  return { id: account };
}

function accountRead(body: string): string | null {
  try {
    const { account } = JSON.parse(body);
    return typeof account === "string" ? account : null;
  } catch {
    return null;
  }
}

// [prefetch] .sign_in
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    before: db.query(
      "SELECT count(*) AS items, ?1 AS account FROM items WHERE created_at <= ?2",
      [ctx.user, ctx.now],
    ),
    votes: db.query("SELECT count(*) AS votes FROM votes WHERE visitor = ?1", [ctx.id]),
  };
}

// [handle] .sign_in
export function handle(ctx: HandleContext): string | { status: string; session: { signIn: string } } {
  if (ctx.user === ctx.id) return "already";
  return { status: "ok", session: { signIn: ctx.id } };
}

// [render] .sign_in
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.run("signedIn(account, before, items, votes, at)", {
        account: ctx.id, before: ctx.prefetched.before.account,
        items: ctx.prefetched.before.items, votes: ctx.prefetched.votes.votes, at: ctx.now,
      });
      return;
    case "already":
      page.sig({ message: "You are signed in as that one." });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
