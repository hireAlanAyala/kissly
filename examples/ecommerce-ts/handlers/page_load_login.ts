import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page } from "tigerweb-node";

// [route] .page_load_login
// match GET /login
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// [prefetch] .page_load_login
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  // The account of the user signed in on this browser; none (no row)
  // when nobody is.
  return {
    account: db.query("SELECT email FROM users WHERE user_id = ?1", [ctx.user]),
  };
}

// [handle] .page_load_login
export function handle(_ctx: HandleContext): string {
  return "ok";
}

// [render] .page_load_login
export function render(ctx: RenderContext, page: Page): void {
  // Who is signed in on this browser, if anyone.
  const account = ctx.prefetched.account;
  if (ctx.user !== null && account) {
    page.html(`<div data-user="${ctx.user}">Signed in as ${account.email}</div>`, {}); return;
  }
  page.html(`<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<title>Login</title>
</head>
<body>
<script type="kissly">
sig email = "";
sig email_error = "";
sig code = "";
sig code_error = "";
sig message = "";
async function ask() {
  await action.request_login_code(null, { email });
}
async function sign_in() {
  await action.verify_login_code(null, { email, code });
}
</script>
<h1>Login</h1>
<form onsubmit="ask()">
  <label for="email">Email</label>
  <input id="email" autocomplete="email" value="{{email}}" oninput="email = this.value">
  <span id="email-error" class="error" role="alert">{{email_error}}</span>
  <button>Send me a code</button>
</form>
<form onsubmit="sign_in()">
  <label for="code">Code</label>
  <input id="code" autocomplete="one-time-code" value="{{code}}" oninput="code = this.value">
  <span id="code-error" class="error" role="alert">{{code_error}}</span>
  <button>Sign in</button>
</form>
<p id="message" role="status">{{message}}</p>
</body>
</html>`, {});
}
