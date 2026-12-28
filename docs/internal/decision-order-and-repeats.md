# Decision: order and repeats are the application's

Owner, 2026-12-27.

**Kissly says which call of which page an action is (`ctx.dispatch`). It
does nothing about an older call that arrives late, or about one that
arrives twice.** Both run.

## Why

Kissly provides what it can guarantee without knowing the application.
Whether an older call is stale depends on what it does: an older move of a
card is, an older comment is not. Refusing a repeat by ourselves assumes
more about the application than we want to, and would be one more hidden
mechanism.

If something is to happen one at a time, the first call disables it: the
button, or the card, until its answer comes.

What must not happen twice in the data is a rule of the application, and
goes where its other rules go: a `UNIQUE`, an id made before the call, a
check of the row in the handler (`../guide/where-a-rule-goes.md`). That
also holds for what a disabled button cannot see: another tab, and a
request the network delivers again.

## Where this differs from TigerBeetle

TigerBeetle lets a client have one request in flight, ignores an older one
and answers a repeat with the stored reply. Its adviser called running a
repeat the worse half of our default, and proposed remembering, for each
page, the calls already seen.

We cover other ground. Its clients are programs that put thousands of
events in one request, so waiting costs them little, and its events have
one meaning, which it knows. Ours are people pressing buttons, and actions
whose meaning only the application knows.

## What was turned down

- A queue in the page (`../plans/saves-in-order.md`): everybody waits.
- Refusing a repeated call in the server.
