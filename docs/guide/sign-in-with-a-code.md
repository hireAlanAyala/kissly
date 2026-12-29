# Signing in with a code sent by email

A person types an email address, gets a code, and types it in. There is no
password to keep, to lose or to steal. This page is the whole of it, with
its limits.

**Everything is counted by browser, not by address.** Anybody can type
anybody's address. If five wrong tries ended "the code of
ann@example.com", a stranger could end every code Ann asks for, and she
would never get in. So a code belongs to the browser that asked for it,
`ctx.visitor`, and works only there.

## The table and the limits

```sql
CREATE TABLE users (
  user_id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE
);

-- One row for each code asked for.
CREATE TABLE login_codes (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL,
  visitor TEXT NOT NULL,
  code TEXT NOT NULL,
  sent_at INTEGER NOT NULL,
  sent_us INTEGER NOT NULL,  -- which came last
  wrong INTEGER NOT NULL DEFAULT 0,
  mail TEXT NOT NULL CHECK (mail IN ('sending', 'sent', 'failed'))
);
CREATE INDEX login_codes_by_visitor ON login_codes (visitor, sent_at);
```

```ts
// login.ts
const minute = 60_000;

export const code_lasts_ms = 10 * minute;
export const codes_apart_ms = minute;
export const codes_an_hour_max = 5;
export const wrong_max = 5;

/** The address as it is compared and stored, or "" for what is none. */
export function email_of(typed: unknown): string {
  const email = String(typed ?? "").trim().toLowerCase();
  return email.length <= 254 && /^[^\s@]+@[^\s@]+$/.test(email) ? email : "";
}
```

## Asking for a code

```ts
// request_code.ts
import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";
import { codes_an_hour_max, codes_apart_ms, email_of, wrong_max } from "./login.ts";

// [route] .request_code
// match POST /login/code
export function route(req: RouteRequest): RouteResult | null {
  return { data: { email: email_of(JSON.parse(req.body).email) } };
}

// [prefetch] .request_code
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    // `last`: the last code that can still be used.
    asked: db.query(`SELECT count(*) AS count, max(CASE WHEN wrong < ?3 AND mail != 'failed' THEN sent_at END) AS last
      FROM login_codes WHERE visitor = ?1 AND sent_at > ?2`, [ctx.visitor, ctx.now - 3_600_000, wrong_max]),
  };
}

// [handle] .request_code
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { asked } = ctx.prefetched;
  if (ctx.data.email === "") return "email_invalid";
  if (asked.last !== null && ctx.now < asked.last + codes_apart_ms) return "too_soon";
  if (asked.count >= codes_an_hour_max) return "too_many";
  const id = ctx.random.id("code");
  const code = String(ctx.random.int("digits", 100_000_000)).padStart(8, "0");
  db.execute("INSERT INTO login_codes (id, email, visitor, code, sent_at, sent_us, mail) VALUES (?1, ?2, ?3, ?4, ?5, ?6, 'sending')",
    [id, ctx.data.email, ctx.visitor, code, ctx.now, ctx.now_us]);
  worker.send_code(id, { email: ctx.data.email, code });
  return "ok";
}

// [render] .request_code
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.sig({ asked: true, message: "A code is on its way. It works for ten minutes, in this browser." }); return;
    case "email_invalid": page.sig({ message: "That is not an email address." }); return;
    case "too_soon": page.sig({ message: "You asked less than a minute ago. Look in your mail first." }); return;
    case "too_many": page.sig({ message: "That is a lot of codes. Try again in an hour." }); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

A code that five wrong tries ended, or whose mail failed, does not hold back
the next: whoever is told "Ask for a new one" can, at that moment.

The answer is the same whether or not the address has an account, so nobody
can use it to find out who does.

A [worker](workers.md) sends the mail:

```ts
// send_code.ts
import type { WorkerContext, ReadDb } from "tigerweb-node";
import { action } from "tigerweb-node";
import { mail_service } from "./mail_service.ts";

// [worker] .send_code
// timeout 10s
// failed .code_failed
export async function send_code(ctx: WorkerContext<{ email: string; code: string }>, db: ReadDb) {
  await mail_service.send({ to: ctx.data.email, subject: `Your code is ${ctx.data.code}`, key: ctx.id, signal: ctx.signal });
  action.code_sent(ctx.id, {});
}
```

`mail_service.ts` is yours: one `fetch` to the company that sends your mail.
`code_sent` and `code_failed` write what came of it. This is the first; the
second writes `failed`:

```ts
// code_sent.ts
import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .code_sent
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {};
}

// [handle] .code_sent
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute("UPDATE login_codes SET mail = 'sent' WHERE id = ?1", [ctx.id]).expectRows("any");
  return "ok";
}
```

A code whose mail failed is not taken back: the mail may have gone out all
the same.

## Giving it back

```ts
// sign_in.ts
import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { code_lasts_ms, email_of, wrong_max } from "./login.ts";

// [route] .sign_in
// match POST /login
export function route(req: RouteRequest): RouteResult | null {
  const { email, code } = JSON.parse(req.body);
  return { data: { email: email_of(email), code: String(code ?? "").replace(/[^0-9]/g, "") } };
}

// [prefetch] .sign_in
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    sent: db.query(`SELECT id, code, sent_at, wrong FROM login_codes WHERE email = ?1 AND visitor = ?2
      ORDER BY sent_us DESC LIMIT 1`, [ctx.data.email, ctx.visitor]),
    user: db.query("SELECT user_id FROM users WHERE email = ?1", [ctx.data.email]),
  };
}

// [handle] .sign_in
export function handle(ctx: HandleContext, db: WriteDb) {
  const { sent, user } = ctx.prefetched;
  if (!sent) return "code_wrong";
  if (ctx.now >= sent.sent_at + code_lasts_ms || sent.wrong >= wrong_max) return "code_over";
  if (ctx.data.code !== sent.code) {
    db.execute("UPDATE login_codes SET wrong = wrong + 1 WHERE id = ?1", [sent.id]).expectRows(1);
    return { status: "code_wrong", keep: true };
  }
  // Used, and the ones before it with it.
  db.execute("DELETE FROM login_codes WHERE email = ?1 AND visitor = ?2", [ctx.data.email, ctx.visitor]).expectRows("any");
  if (user) return { status: "ok", session: { signIn: user.user_id } };
  const user_id = ctx.random.id("user");
  db.execute("INSERT INTO users (user_id, email) VALUES (?1, ?2)", [user_id, ctx.data.email]);
  return { status: "ok", session: { signIn: user_id } };
}

// [render] .sign_in
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.run("location.assign(url)", { url: "/" }); return;
    case "code_wrong": page.sig({ message: "That is not the last code we sent to this browser." }); return;
    case "code_over": page.sig({ message: "That code is over. Ask for a new one." }); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

- **The last code is found by [`now_us`](prefetch.md#which-write-came-first-now_us)**,
  which no two writes share, as `now` may be.
- **`keep: true`** saves the count of a wrong try. A refusal saves nothing
  without it, and a stranger could guess for ever.
- **The first sign-in makes the account.** It has an id of its own, not the
  browser's: one browser may sign in as several people.
- **`session: { signIn: ... }`** is what signs the browser in, once the
  writes are saved ([sessions](sessions.md)).

## The page

```html
<script type="kissly">
sig email = "";
sig code = "";
sig asked = false;
sig message = "";
</script>
<h1>Sign in</h1>
<form onsubmit="action.request_code(null, { email })">
  <label for="email">Email</label>
  <input id="email" type="email" autocomplete="email" value="{{email}}" oninput="email = this.value">
  <button>Send me a code</button>
</form>
<form hidden="{{!asked}}" onsubmit="action.sign_in(null, { email, code })">
  <label for="code">Code</label>
  <input id="code" inputmode="numeric" autocomplete="one-time-code" value="{{code}}" oninput="code = this.value">
  <button>Sign in</button>
</form>
<p role="status">{{message}}</p>
```

## Old codes

A row is needed for its code, and for the hour it is counted in. A
[cron](cron.md) of `// every 1h` deletes the rest:

```ts
// [handle] .purge_codes
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute("DELETE FROM login_codes WHERE sent_at <= ?1", [ctx.now - 3_600_000]).expectRows("any");
  return "ok";
}
```

## The test that matters most

```test
test: a stranger who guesses does not lock the owner out

eve POST /login/code {"email": "ann@example.com"}
    -> request_code ok
let mail = SELECT id FROM login_codes
let code = SELECT code FROM login_codes
let wrong = SELECT printf('%08d', (code + 1) % 100000000) FROM login_codes
send_code $mail ends code_sent {}
    given {"email": "ann@example.com", "code": "$code"}
    -> ok
eve POST /login {"email": "ann@example.com", "code": "$wrong"}
    -> sign_in code_wrong
eve POST /login {"email": "ann@example.com", "code": "$wrong"}
    -> sign_in code_wrong
eve POST /login {"email": "ann@example.com", "code": "$wrong"}
    -> sign_in code_wrong
eve POST /login {"email": "ann@example.com", "code": "$wrong"}
    -> sign_in code_wrong
eve POST /login {"email": "ann@example.com", "code": "$wrong"}
    -> sign_in code_wrong
eve POST /login {"email": "ann@example.com", "code": "$code"}
    -> sign_in code_over

ann POST /login/code {"email": "ann@example.com"}
    -> request_code ok
let mail2 = SELECT id FROM login_codes WHERE wrong = 0
let code2 = SELECT code FROM login_codes WHERE wrong = 0
send_code $mail2 ends code_sent {}
    given {"email": "ann@example.com", "code": "$code2"}
    -> ok
ann POST /login {"email": "ann@example.com", "code": "$code2"}
    -> sign_in ok
```

Write the others too: a new code right after five wrong tries, a code used
twice, one given back after ten minutes, a right code in another browser, and
a sixth code in one hour.

## What this does not stop

A program can throw its cookie away and be a new browser at each request. It
can then have many mails sent to one address, and gets five guesses for
each. Two things keep that harmless:

- **Eight digits, not six.** Five guesses in a hundred million: it would
  take twenty million mails to get in once.
- **A limit by network address, in the proxy** in front of your server. Only
  the proxy sees where requests come from.

Do not answer it with a limit by email address. That stops the program, and
lets it shut out the owner.
