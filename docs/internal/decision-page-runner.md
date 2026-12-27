# The page's side: what is sent, and what runs it

A direction of the owner's, 2026-12-27, not built: "the client page
system should also start to separate. There's a world where we can have a
kotlin page runner instead of a browser runner. As long as it has the same
primitives. Send gui as code via sse. Send code to run immediately, and
send client side state."

It is the third side of the framework, beside the handler's language
(`decision-adapter-core.md`) and the database
(`decision-database-adapter.md`).

## The bet

The owner, the same day: "we don't need to figure out what the other
client adapters might be. But bet on the fact that we can send payloads to
the client that can then drive the client from the server."

So this is what is held to, and the rest of this document is notes:

- **The server drives the client, by what it sends.** What a page shows,
  what it runs and what it knows arrive as payloads in an answer.
- **The payload is the boundary.** The server does not know what will draw
  it, and the client does not know why it was sent.
- **A change that goes round it is refused**: a rule of the application
  that lives only in the client, or a client that has to be asked before
  the server can answer.
- **No other client is designed**, named or planned for. What is said
  below of a phone is kept as what was found, not as work.

## The primitives

They exist, and the wire has them apart (`../plans/client-travel.md`):

| | Sent by a render | In a browser | In another runner |
|---|---|---|---|
| The interface, as code | `page.html` | HTML | the runner's own form of a screen |
| Code to run now | `page.run` | JavaScript | what the runner can run |
| The page's state | `page.sig` | names and plain values | the same |
| Asking the server | `action.name(...)` | a call | the same |

An answer is a list of these, in order, applied whole or not at all, over
one server-sent event.

## Three parts, and each knows one thing

| | Knows |
|---|---|
| The framework | who is asking, which action, that an answer is a list of pieces with a build and a sum, which live page is owed a render, and when |
| The page's adapter, at the build | how its interface is written: HTML's elements, `{{ }}`, a script's names. It checks the pieces and compiles them |
| The runner, on the person's device | how to put them on a screen |

## Where it stands

**Apart already.** The server carries the pieces and reads no markup.
What to do with an answer (which arrives late, which stream owns an
element, what an older build may do) is one pure function with no DOM in
it (`packages/client/src/arrival.js`): a runner in another language is a
second writing of those rules, tried by the same random orders. The
build's browser rules are in files of their own (`client_*.zig`).

**Not apart.** To be settled before a second runner, and none of it now:

1. The first answer of a navigation is an HTML document. A runner that is
   not a browser needs only the list, from the first request on.
2. Pieces are named for the browser: `html`, `js`.
3. The failure page is HTML the framework writes itself. It would be said
   as facts (nothing changed, saved but not shown, the reference), and
   drawn by the runner.
4. The visitor is a cookie; a runner keeps the same value its own way.
5. What refuses a write from another site rests on a browser's headers.
6. Elements are found by id or by CSS selector.
7. `check` reads a page's text and forms as HTML.

## Rules for a runner

- **The same primitives and no more.** One that needs a fifth has shown
  that ours are wrong, or that it is not a runner of ours.
- **One rule of arrival for all**, with the same tests.
- **It says what it cannot do, as a database's adapter does.** The page's
  side is held to less than the server's: the owner, 2026-12-22,
  guarantees in the client only where they are possible and natural to it.
- **The server is the truth**, whatever draws it: a runner keeps no rows.

## What is hard

- **Code sent to a phone.** Read in the stores' own rules, 2026-12-27.
  - Google Play refuses a program that downloads compiled code (dex, JAR,
    .so). It excepts code run by an interpreter or a virtual machine that
    reaches Android's functions only indirectly.
  - Apple is stricter (2.5.2): an app may not "download, install, or
    execute code which introduces or changes features or functionality".
    Rule 4.7 lets an app offer HTML5 and JavaScript mini apps, with duties
    of its own, and they may not reach the phone's own functions without
    Apple's permission (4.7.2). An app that is no more than a repackaged
    website is refused (4.2).
  - So the interface sent as a tree, the page's state and the calls to the
    server look safe, being data; no rule names them. Kotlin or Swift
    compiled on the server and sent is out. **`page.run` is the one
    primitive at risk.** The safe form is a function that shipped inside
    the app, named by the server and given plain values. Free scripts in an
    interpreter are allowed by Google and a matter of judgement at Apple.
  - Apple's developer agreement says more about interpreted code, and has
    not been read. It is to be, before a runner for iOS is designed.
- **One application on two devices.** A page is markup in a render, and a
  phone's screen is another markup. Either an action has a render for
  each, or one form is drawn by both. The first repeats and is plain; the
  second is a new language of interfaces, which is a product of its own.
  Not decided.
- **Without a connection.** Nothing here works offline, and it is not
  promised to.

## What is worth doing now

Only what makes the browser's side more certain, as with the database:

1. A list of what the page's side promises (an answer is whole; an older
   answer never covers a newer; what a stream draws nothing else touches;
   a value is never read as markup), each with its test. The form is
   `../plans/database-guarantees.md`'s.
2. No new knowledge of HTML in the server or in the universal rules of the
   build. What is there is moved when its file is worked on.

No second runner before MVP 2.0, and no interface drawn from one example.
