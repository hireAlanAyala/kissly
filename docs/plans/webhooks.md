# A call from another service (webhooks), and choosing an HTTP status

**Approved by the owner, 2026-12-26**, every choice as picked below, with
one addition: an `// http` line gives its reason after a colon, and the
build refuses it without one (`../internal/decision-opt-out.md`). `stripe`
and `paddle` are the first schemes; both formats are checked against the
providers' own documents before anything is built. It comes after the
syntax already ruled and waiting (`mvp-2.md`).

**Put off by the owner, 2026-12-27.** Most services that send a message
can also be asked, and then no signature is needed: the message is a
reason to ask, a worker asks, an action decides, and a cron asks about
what no message came for (the recipe "Ask, don't trust"). This design
waits for a service that cannot be asked.

What follows is the design as approved.

2026-12-26. Nothing built. **[R]** read in the code or documents; **[S]** supposed.

## For the owner

**Recommendation.** Two annotations on a route; no new call in any SDK.

1. `// signed <scheme> <VARIABLE>` marks a route as another service's.
   The **server** checks the signature before any handler runs. The
   handler sees no header and no secret, and the check cannot be
   forgotten: the route cannot be marked without it.
2. `// http <status> <code>: <reason>`: one business status of this operation is
   answered with that HTTP code, on any route. This is today's opt-in:
   the handler still returns its own word (`"order_missing"`), and the
   code follows from a table the build checks.

**What it gives.** A payment's call is answered 200 only after its writes
are committed. Anything else (bad signature, full server, a handler that
threw, a timeout) is answered with an error by the server itself, so the
provider sends it again. And a page that is gone can say 404 to a search
engine, with one line. Ordinary routes do not change: 200 always, unless
a route has an `// http` line; a person's failure page stays 200.

**The strongest objection.** The list of providers' signing schemes is
ours to keep, and one that signs with certificates (PayPal, Amazon SNS,
Discord) cannot be served at all. I still pick it: the check is a
guarantee, so the framework's; it is written once, not per language; and
a recorded call replays with no secret on the developer's machine.

**Choices that are yours** (my pick first):

1. **Schemes at first**: `stripe` and `paddle` only. The others (GitHub,
   Svix, Shopify, Slack) need choice 2.
2. **`// header <Name>`**, to give a route named headers (GitHub's event
   type and Svix's event id are only there): later, not now.
3. **The opt-in's word**: `// http`. `// status` clashes with the
   business status.
4. **Codes allowed**: a short list, 400 403 404 409 410 422 429 500 503;
   not every 4xx and 5xx.
5. **A handler that throws on a service's route**: 500, so it is sent
   again and succeeds after a fix; 200 would lose the payment.
6. **A webhook route has no render**; its answer is one line of text.
   Providers that want a body echoed (Slack's first call) wait.

## The developer's whole code, one payment webhook

Today's syntax [R: `cancel_order.ts`], parameters as a list per
`decision-one-call-shape.md`. A route that returns `data` and no id [S].

```ts
// [route] .stripe_event
// match POST /hooks/stripe
// signed stripe STRIPE_WEBHOOK_SECRET
// http order_missing 503: the order may arrive after its payment
export function route(req: RouteRequest): RouteResult | null {
  const event = JSON.parse(req.body);
  return { data: { event: event.id, type: event.type,
                   order: event.data.object.metadata?.order_id ?? "" } };
}
// [prefetch] .stripe_event
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    seen: db.query("SELECT 1 AS yes FROM stripe_events WHERE id = ?1", [ctx.data.event]),
    order: db.query("SELECT payment_status FROM orders WHERE id = ?1", [ctx.data.order]),
  };
}
// [handle] .stripe_event
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.seen) return "seen";
  if (ctx.data.type !== "payment_intent.succeeded") return "ignored";
  if (!ctx.prefetched.order) return "order_missing";
  db.execute("INSERT INTO stripe_events (id) VALUES (?1)", [ctx.data.event]).expectRows(1);
  db.execute("UPDATE orders SET payment_status = 'paid' WHERE id = ?1", [ctx.data.order]).expectRows(1);
  return "ok";
}
```

Plus `stripe_events (id TEXT PRIMARY KEY)` in the schema.

## What is settled

**Marking.** `// signed <scheme> <VARIABLE>` under `[route]`. The build
refuses: a method other than POST; an unknown scheme (listing them); a
`[render]`; `// live`; another route with the same method and pattern;
the variable `SECRET_KEY`; more than 16 signed routes. Nothing like
either annotation was ruled on before [R: grep of decisions and plans].

**What route and handle are given.** What every route is given [R:
`route_request.ts`]: method, path, the exact body, params, time, random;
`visitor` and `user` empty, as a worker's completion has [R]. No
headers. No cookie is read or set; a sign-in from its handle is refused.

**The signature.** Checked when the request is parsed and its route
matched, before a slot is taken, where the cross-site check sits [R:
`cross_site.zig`], which still runs. Over the raw bytes, in constant
time; a timestamp over 300 s off is refused (Stripe's own default).
Providers, from memory, not checked on the web. Sure: Stripe
(`Stripe-Signature: t=..,v1=..`, HMAC-SHA256 hex of `t.body`); GitHub
(`X-Hub-Signature-256`, the body, no timestamp). Fairly sure: Paddle
Billing (`Paddle-Signature: ts=..;h1=..` of `ts:body`; check before
building), Svix (three headers), Shopify, Slack. No fit for one HMAC
table: Twilio (SHA-1 over address and form fields), PayPal, SNS, Discord.

**The secret.** Read from the named variable at start; unset or under
16 bytes stops a production start, naming it. `dev` runs with a printed
development secret, as `SECRET_KEY` does [R]. It is taken out of the
handlers' environment, as #132 does for `SECRET_KEY`.

**The failure record keeps** the CALL as today, body included (personal
data, like any record); never the signature or the secret: headers are
not in a CALL [R]. A refused signature takes no slot and leaves no
record; it is counted and warned of, bounded, as cross-site refusals [R].

**Which outcome answers what** on a signed route (the body: one line of
text with the outcome and the reference):

| Outcome | Status |
|---|---|
| Handle returned any status, commit done (`ok`, `seen`, `ignored`, `not_found`) | 200 |
| The same, and the status has an `// http` line | that code |
| No signature, one that does not hold, a stale timestamp; over the size limit; `route` returned null | 400 |
| `route` or `handle` threw; an answer over a limit; a write or constraint failed | 500 |
| No slot, no handler process, timeout, process died, wait for the turn gave up | 503 |
| Malformed HTTP | closed, as today [R] |

A status other than `ok` writes nothing unless `keep` [R:
`where-a-rule-goes.md`], so a mapped error and "send again" agree.

**Sent twice.** Later: the developer's own table of event ids, as above;
which field is the id is theirs, so the framework does not dedupe. At
once: one mutation at a time between reading and committing [R:
`decision-mutation-turn.md`], so the second reads the first's row; the
PRIMARY KEY is the backstop (500, then `seen` on the resend).

**Limits.** Body: the project's limit, 4,096 by default, at most 65,535
[R: `http.zig`]; a larger event is 400 for ever, so the guide says to
raise `body_max` (how large Stripe's get: [S]). Signatures read from one
header: 8 (a rolling secret). Timestamp: 300 s. Signed routes: 16.
Secret: 16 to 256 bytes. Time to answer: the existing 5 s [R].

**Tests, `check`, replay.** A written test's step is unchanged:
`stripe POST /hooks/stripe {...}`, `-> stripe_event ok`; the runner signs
with a fixed test secret, and twice is the step written twice. One new
word, `answers 503`. `check` sends duplicates and out of order. Replay
and CALL-as-text need nothing: a CALL exists only after the check.

**Cost per request.** No signed route in the project: none. With one: a
name comparison per header line of every request, and on the signed
route one HMAC-SHA256 of the body, about 10 microseconds for 4 KiB [S].

## Choosing an HTTP status, on any route

**There is a clean way: a mapping, not a call.** `// http <status>
<code>: <reason>` under `[route]`. The handler still returns its word, the render
still makes the page, and the server writes the code from a compiled
table. Always-200 objected to two signals for one fact [R]; here the
code is derived from the status, so they cannot disagree. No wire
change, the same line in every language, plainly an exception.

- **The build refuses**: a line with no reason; a status the handle never
  returns; `ok`; a
  code off the list; on a signed route, a mapped status returned with
  `keep` (saved, yet the service told to send again).
- **Codes.** Never 1xx, 204, 304 (no body), 3xx (redirects are
  JavaScript, ruled), 401, 405, 407, 426 (each needs a header), 408.
- **The browser engine** reads an answer's body whatever the code [R:
  `engine.js`, `plainAnswer` checks no status]; that nothing else needs
  200 is [S]. A live stream is already open with 200, so the mapping
  counts only for the plain request.
- **Beside the automatic error** they never meet: the mapping applies
  when the handle returned a status, the automatic one when it did not.
  The marking stays needed (the signature, and a handler that never
  ran), but nobody has to throw to be sent the call again.
- **Record, tests, replay**: the handler's answer is the same bytes.
- **Rejected**: `return { status, http: 404 }` (a run-time value in
  every SDK, a wire change, the word clash); `page.status` in render (a
  webhook has none, a stream cannot send it); a thrown error.

## Alternatives rejected for the signature

- **Headers given to `route`, a helper checks**: any provider works, but
  the secret lives with the handlers, it is written per language,
  forgetting is caught only by a build guess, and a replay without the
  secret answers differently.
- **A scheme described in the annotation**: a small language for
  cryptography, easy to get subtly wrong.
- **An error status for every framework failure**: against the ruling.

**Left out of a first version:**
`// header`; more schemes; certificate providers; two secrets at once; a
body in the answer; a body limit per route; sending a signed call by hand.

## Size and files [S]

About 2,000 lines, over half tests. New: `framework/service_signature.zig`
(schemes, generated vectors, a fuzzer also in `cfo.zig`),
`sim_sidecar_services.zig`. Changed: the scanner and its diagnostics,
`framework/project.zig`, `app.zig`, `http.zig`, `http_response.zig`,
`server.zig`, `server_answers.zig`, `server_failures.zig`, `main.zig`,
`supervisor.zig`, `dispatch.ts`, `codegen.ts`, both 200 decisions, a guide.
