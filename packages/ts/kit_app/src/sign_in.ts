// Signing in with a code that was sent: read by who is asking and by
// the time.

import type {
  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
  RenderContext, Page,
} from "kissly";

/** How long a code is good for, in milliseconds. */
const code_life_ms = 10 * 60 * 1000;
/** The digits of a code: a longer one is no request. */
const code_max = 6;

// [route] .sign_in
// match POST /sign-in
export function route(req: RouteRequest): RouteResult | null {
  let code: unknown;
  try {
    code = JSON.parse(req.body).code;
  } catch {
    return null;
  }
  if (typeof code !== "string") return null;
  if (new TextEncoder().encode(code).length > code_max) return null;
  return { data: { code } };
}

// [prefetch] .sign_in
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    account: db.query("SELECT email FROM users WHERE id = ?1", [ctx.user]),
    code: db.query(
      "SELECT user_id, sent_at FROM codes WHERE code = ?1 AND sent_at > ?2",
      [ctx.data.code, ctx.now - code_life_ms],
    ),
  };
}

// [handle] .sign_in
export function handle(
  ctx: HandleContext,
  db: WriteDb,
): string | { status: string; session: { signIn: string } } {
  if (ctx.prefetched.account) return "signed_in_already";
  const code = ctx.prefetched.code;
  if (!code) return "code_unknown";
  db.execute("INSERT INTO sign_ins (user_id, at_us) VALUES (?1, ?2)", [code.user_id, ctx.now_us], {});
  return { status: "ok", session: { signIn: code.user_id } };
}

// [render] .sign_in
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.run("location.assign(to)", { to: "/" });
      return;
    case "code_unknown":
      page.sig({ message: "That code is not one we sent." });
      return;
    case "signed_in_already":
      page.sig({ message: "You are signed in." });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
