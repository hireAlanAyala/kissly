# Writing an adapter: the rules

An adapter lets a developer write a Kissly application in one language. It
runs the developer's actions in a program of its own, beside the server, and
answers the server's calls. This page is the rules an adapter is held to. How
to build one, step by step, is not written yet.

Four rules come first. The rest are in the table at the end.

1. **Every phase says what happens next, Kissly makes it happen, and saying
   nothing is illegal.**
2. **An adapter gives everything Kissly offers, and adds nothing of its own.**
3. **One list holds every name. A new name goes to all languages or to none.**
4. **We do not stop a dishonest author.** "Official" means we read the code
   and ran the checks ourselves.

The kit (`zig build test-kit -Dadapter=<folder>`) runs an adapter against
these rules and prints, for each: met, NOT MET, not checked yet, or declared
by the author. Running the kit on somebody's adapter runs their code, with
your rights.

## 1. Every phase says what happens next

An action has four phases. Each one ends by saying something, and Kissly
acts on what it said:

| Phase | How it says what happens next | What Kissly then does |
|---|---|---|
| `route` | returns the request's id and data, or the language's "nothing" | runs the action, or turns the request away |
| `prefetch` | returns its queries, each under a name | runs them and hands the rows to `handle` |
| `handle` | returns a status, and says its writes through `db` | saves the writes, all or none |
| `render` | writes the page through `page` | sends it |

The developer is in control of a phase's code, so a phase always returns
something normal. A helper may pass an error to its caller as the language
likes; the phase settles it, usually into a status the render shows.

**What it means for you.** Your adapter never guesses. When a phase did not
say what happens next, the request fails and nothing is saved:

- **An error passed up out of a phase** (a throw, an error value the phase
  did not settle). Answer the call with a failure that names the phase and
  the action, `[handle] .add_note: why`. Do not answer with a page of your
  own, and do not send half of what the phase had said so far. The process
  goes on, and answers the next request as if this one had not happened.
- **A catch that says nothing** (the error is caught and dropped, and the
  phase carries on with no value). Where your language lets the build see
  it, the build refuses it and tells the developer what to write instead.
- **A render that writes nothing.** Fail the request in the render's name.
  An answer with no page shows the visitor nothing and tells nobody.

Right: the helper fails, the phase settles it.

```ts
export function handle(ctx, db) {
  const price = priceOf(ctx.prefetched.item);   // may fail
  if (price === null) return "no_price";        // settled: the render shows it
  db.execute("UPDATE items SET price_cents = ?1 WHERE id = ?2", [price, ctx.id]);
  return "ok";
}
```

Wrong: the phase says nothing on one path.

```ts
export function render(ctx, page) {
  if (ctx.status === "ok") page.html("<p>Saved</p>", {});
  // any other status: nothing written, nothing said
}
```

**How it is checked.** The kit asks a request that fails in each phase and
checks that the answer is a failure, that the process lives, and that the
requests asked after it are answered exactly as before (`after-throw`). An
action whose helper fails and whose phase settles it, and a render that
writes nothing, are not in the kit yet (`phase-says`). What a build refuses
we check by reading it.

## 2. Everything Kissly offers, and nothing of its own

A developer who moves from one language to another finds the same things,
written the way the new language writes them. Nothing is missing, and there
is no extra feature that exists in one language only.

**What it means for you.** If Kissly has it, your adapter has it. What your
adapter does not have yet it refuses in words that say so; it never
half-works. You add no helper, option or shortcut of your own, however
useful: propose it for every language instead.

Right: `ctx.random.id("note")` is there, and gives the bytes the vectors
say. Wrong: a `ctx.cache` that only your adapter has; or a `page.run` that
quietly does nothing.

**How it is checked.** "Everything": the kit's app uses each thing Kissly
offers, and an adapter that lacks one is NOT MET (`everything`; the app is
four actions so far and does not reach everything yet). "Nothing of its
own" is declared by the author in `adapter.json`, and we read the code
before an adapter is called official (`nothing-added`).

## 3. One list holds every name

Every name a developer can use (a phase's shape, what a context holds, what
a route is given, what a phase returns) is a row of one list,
`packages/vectors/surface.json`. Every adapter is compared with it.

**What it means for you.** You may differ from the list only in how your
language writes things: the case of a name, how options, "nothing" and
lists are written, the name of a type, who holds the bytes of a result.
Anything else that is on no row does not go in. A new name is proposed for
all languages, and lands in all or in none.

Right: `query_all` in Zig for the list's `queryAll`. Wrong: `ctx.arena`,
which is on no row.

**How it is checked.** Not by the kit yet (`one-list`): the list covers
about a third of the names today. Until it covers all, we check by reading.

## 4. We do not stop a dishonest author

An adapter is code a person chooses to run, like any open source package.
Trusting its author is that person's decision. The kit helps an honest
author find mistakes, and shows a user which rules an adapter does not
meet. An adapter that wants to cheat can recognise the kit and give it the
answers it wants; nothing is built against that, and the kit does not
replace reading the code.

**What it means for you.** A report you send with your adapter does not
count. Only a report made by our CI, or by the user on their own machine,
does. "Official" is our word: it means we read the code and ran the checks
ourselves.

Right: "the kit, run by you, prints 5 met and 2 NOT MET". Wrong: "official",
or "passes the kit", written by the author.

**How it is checked.** It is not a check. It is what the word means.

## Every other rule

This table is made from `packages/kit/rules.json`, the one list the kit
runs. A test fails when the two differ (`src/kit_forms.zig`).

<!-- rules: made from packages/kit/rules.json -->
| Rule | What it says | Who checks |
|---|---|---|
| `bytes` | it decodes every case of every required vector file, with the command it names for each | the kit checks it |
| `same-answer` | the same CALL gets the same answer whatever CALLs came before it, and in a fresh process | the kit checks it |
| `no-leak` | no byte of an earlier visitor's CALL shows up in a later answer | the kit checks it |
| `after-throw` | a request asked after one that failed, in any phase, is answered as it was before, in whatever way the language has for a phase to fail | the kit checks it |
| `phase-says` | every phase says what happens next, by its return or through db and page; a phase that says nothing, or passes an error up, fails its request and nothing is saved | the kit will check it; not yet: the kit's app has no action whose helper fails and whose phase settles it yet |
| `after-bug` | where a bug ends the process, only the request it was answering fails: no half answer is written, and the process that takes its place answers the next as before | the kit will check it; not yet: it is built with the share through a real server |
| `limits` | a value exactly at each limit is carried, and one past it is refused | the kit will check it; not yet: the random CALLs over the pipe are not built yet |
| `malformed` | malformed input is refused, and never answered as if it were good | the kit will check it; not yet: the random CALLs over the pipe are not built yet |
| `memory` | its memory stays flat over a long run of CALLs | the kit will check it; not yet: the random CALLs over the pipe are not built yet |
| `behaviour` | the kit's app, written in it, passes the shared tests | the kit will check it; not yet: the kit's app is not written yet |
| `failure` | READY only when it can answer; it ends when its socket closes; it leaves nothing behind; killed, the next one starts | the kit will check it; not yet: the failure kinds are not built yet |
| `hand-off` | every byte that passes through its own loop arrives whole | the kit will check it; not yet: the transfer test does not take an adapter's loop yet |
| `served` | a share of the same CALLs, sent through a real server, gets the same answers as over the pipe | the kit will check it; not yet: the share through a real server is not built yet |
| `tree` | the build's output for the kit's app equals every other adapter's | the kit will check it; not yet: the kit's app is not written yet |
| `everything` | it gives a developer everything the framework offers, in their own language: the kit's app uses each thing, and what an adapter lacks is refused in words | the kit will check it; not yet: the kit's app is not written yet |
| `one-list` | every name a developer can use is on the one list of all languages (packages/vectors/surface.json); a name on no row is not met | the kit will check it; not yet: the list does not cover every name yet, and no adapter prints its names |
| `benchmark` | it has its benchmark, which runs and prints its figures | the kit checks it |
| `messages` | its message for each situation names the developer's file and line | the kit will check it; not yet: the message rules wait until a second language has been through the kit |
| `clock` | an action cannot read the machine's clock in a phase | the author declares it; we read the code |
| `randomness` | an action cannot draw randomness other than the operation's | the author declares it; we read the code |
| `outside` | an action cannot reach the network, files, timers or another process in a phase | the author declares it; we read the code |
| `state` | nothing an action keeps in memory reaches a later CALL | the author declares it; we read the code |
| `one-core` | the shared core is linked once in a process, and the adapter has no hand-off of its own | the author declares it; we read the code |
| `nothing-added` | it adds nothing of its own to what the framework offers a developer | the author declares it; we read the code |
<!-- rules: end -->

Two rules in the table decide more than their line says:

- **`bytes`**: a row of the vectors is passed over only when the vectors
  mark it (`skip`). An adapter never chooses a skip of its own.
- **`benchmark`**: no speed is judged. A speed figure names the machine it
  was measured on, or says "not measured".
