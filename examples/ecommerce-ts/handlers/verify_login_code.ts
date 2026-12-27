import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { answer, problem_list } from "./answer.js";
import { any_problem, email_problem } from "./limits.js";

// The wrong guesses that end a code. A code is one of a million, so five
// guesses at it succeed once in 200,000 codes, and a person who mistypes
// needs no more. The schema bounds the count too
// (`login_code_guesses_bounded`).
const wrong_guesses_max = 5;

function problems_of(login: any) {
  return {
    email_error: login.email === "" ? "Give your email address." : email_problem(login.email),
    code_error: /^[0-9]{6}$/.test(login.code) ? "" : "A code is six digits.",
  };
}

// [route] .verify_login_code
// match POST /login/verify
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  const email = String(parsed.email || "");
  const code = String(parsed.code || "");
  return { id: "0".repeat(32), data: { email, code } };
}

// [prefetch] .verify_login_code
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    login_code: db.query("SELECT code, expires_at, wrong_guesses FROM login_codes WHERE email = ?1", [ctx.data.email]),
    user: db.query("SELECT user_id FROM users WHERE email = ?1", [ctx.data.email]),
  };
}

// [handle] .verify_login_code
export function handle(
  ctx: HandleContext, db: WriteDb,
): string | { status: string; session: { signIn: string } } | { status: string; keep: true } {
  // Not a guess: what is not six digits is no code, and is not counted.
  if (any_problem(problems_of(ctx.data))) return "invalid";
  const entry = ctx.prefetched.login_code;
  if (!entry) return "invalid_code";
  // Both in milliseconds since the epoch: `request_login_code` stored
  // its own `ctx.now` plus ten minutes.
  if (entry.expires_at < ctx.now) return "code_expired";
  // After the last guess even the right code is refused: a new one is
  // to be asked for (request_login_code.ts).
  if (entry.wrong_guesses >= wrong_guesses_max) return "too_many_guesses";
  if (entry.code !== ctx.data.code) {
    // A refusal saves nothing unless it says so: this one keeps its
    // count.
    db.execute("UPDATE login_codes SET wrong_guesses = wrong_guesses + 1 WHERE email = ?1",
      [ctx.data.email]).expectRows(1);
    return { status: "invalid_code", keep: true };
  }
  // Consume the code.
  db.execute("DELETE FROM login_codes WHERE email = ?1", [ctx.data.email]).expectRows(1);
  // Sign in as the user with this email. The first time, the user is
  // made, with an id of its own and not the browser's (`ctx.visitor`):
  // one browser may sign up several emails, and each is an account.
  // Every later sign-in, on any browser, finds the user by its email.
  const user = ctx.prefetched.user;
  if (user) return { status: "ok", session: { signIn: user.user_id } };
  const user_id = ctx.random.id("user");
  db.execute("INSERT INTO users (user_id, email) VALUES (?1, ?2)", [user_id, ctx.data.email]);
  return { status: "ok", session: { signIn: user_id } };
}

// [render] .verify_login_code
export function render(ctx: RenderContext, page: Page): void {
  const problems = problems_of(ctx.data);
  switch (ctx.status) {
    case "ok": answer(ctx, page, { ...problems, code: "", message: "Verified" }, "<div>Verified</div>"); return;
    case "invalid": answer(ctx, page, { ...problems, message: "" }, problem_list(problems)); return;
    // Of the code itself: said beside it.
    case "invalid_code": code_refused(ctx, page, "Invalid code"); return;
    case "code_expired": code_refused(ctx, page, "Code expired"); return;
    case "too_many_guesses": code_refused(ctx, page, "Too many wrong codes. Ask for a new one"); return;
  }
  throw new Error("unreachable: " + ctx.status);
}

function code_refused(ctx: RenderContext, page: Page, code_error: string): void {
  answer(ctx, page, { email_error: "", code_error, message: "" }, `<div class="error">${code_error}</div>`);
}
