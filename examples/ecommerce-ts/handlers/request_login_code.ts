import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { answer, problem_list } from "./answer.js";
import { any_problem, email_problem } from "./limits.js";

function problems_of(login: any) {
  return { email_error: login.email === "" ? "Give your email address." : email_problem(login.email) };
}

// [route] .request_login_code
// match POST /login/request
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  return { id: "0".repeat(32), data: { email: String(parsed.email || "") } };
}

// [prefetch] .request_login_code
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {};
}

// [handle] .request_login_code
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (any_problem(problems_of(ctx.data))) return "invalid";
  // Six digits from the action's randomness, kept as text: a code
  // may begin with 0, and `verify_login_code` compares the strings.
  const code = String(ctx.random.int("login_code", 1000000)).padStart(6, "0");
  // Milliseconds since the epoch, as `ctx.now` is.
  const expires_at = ctx.now + 600_000; // 10 minutes
  // A new code takes the place of the one before, and may be guessed at
  // as often as any (verify_login_code.ts).
  db.execute(
    "INSERT INTO login_codes (email, code, expires_at) VALUES (?1, ?2, ?3) ON CONFLICT(email) DO UPDATE SET code = ?2, expires_at = ?3, wrong_guesses = 0",
    [ctx.data.email, code, expires_at],
  ).expectRows(1);
  return "ok";
}

// [render] .request_login_code
export function render(ctx: RenderContext, page: Page): void {
  const problems = problems_of(ctx.data);
  switch (ctx.status) {
    case "ok": answer(ctx, page, { ...problems, message: "Code sent" }, "<div>Code sent</div>"); return;
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
