# Decision: the browser's side, and the ways not taken

What is built is described in `../plans/client-light-state.md` (what a page may hold,
how it is written) and `../plans/client-travel.md` (how an answer reaches the page).
This page keeps why it has that shape: what was proposed from April to December 2026,
by whom it was turned down, and what the seven rounds of advisers and six throwaway
experiments settled. Where it and the two pages differ, they hold.

## The rule under everything

**The application's state changes only through an action that the server commits. The
browser holds nothing that counts.** The owner asked whether that is right to build on
("mission critical for correctness"); the adviser's answer was yes, and that it rests on
the server being the only authority, not on the browser being connected. A lost
connection is an ordinary error, handled in the open.

It is a matter of correctness and not of taste: the answer that is recorded is the page
the person saw, so replay reaches it. A render in the browser would be a second one that
replay cannot reach.

**The browser is not held to the server's guarantees** (owner, 2026-12-22): "it's ok if
the client runtime can't have the same guarantees that the server provides ... Only where
possible and idomatic to our current philosophy and tools". So what survives a swap is the
copied swap's to decide, and is tested in a browser.

Not wanted, said outright: changes shown before the server agrees ("I don't want to
explore optimistic ui", April 2026), working offline, routing in the browser.

## Signals

**A page holds signals: `sig name = value`, one boolean, number or string each.**

| Turned down | Why |
|---|---|
| Lists and objects | They bring back what makes other frameworks hard: whether a change inside one is seen, and loops in the markup. In each of ten hard cases tried (several cards dragged, several toasts, an upload's progress, a countdown), what signals could not say was work that plain JavaScript does in fewer lines. Which row is open is one signal that holds the row's id |
| A signal worked out from others | "No derived possible" (owner). `sig x = a * b` would mean two things, a value kept or a value worked out again, chosen by what the line happens to read. Write `{{a * b}}`, or an ordinary function. All three advisers said no, against the session's view |
| `let` or `const` turned into a signal by how it is used | "can I be a footgun?" (owner, 2026-12-08). `sig` is said |
| A small language of our own for handlers, or a small part of JavaScript with the rest refused | "basically no new extra client syntax" (owner). People and AIs write JavaScript untaught, and a private language grows a word for each need. An experiment with the small part could not write drag and drop |
| `new Function` at run time (the draft of April) | It needs the page's policy to allow any text to run. The build compiles each handler instead |
| A gesture of ours for reordering a list | Too far from native code (owner's doubt, 2026-12-22). Drag and drop is the developer's JavaScript |
| A function call of ours to declare a signal, and `value(x)` round a server's value | The build writes the encoder itself, since 2026-12-31 |

**The server changes a signal only by saying so** (`page.sig`). The first rule was the
one Datastar has: kept unless the server's value changed. In 25 places of 33 features
written on paper it went wrong in 12, silently and set off by other people; the rule
that was built, in 4, each a line missing from a render. What it gives up: a value that
both the person and the server move takes four lines by hand.

**A signal goes by its name on the page**, not by the element that declares it. Two rules
for which element owned it, in the build and in the engine, could disagree, and then a
handler wrote another signal without a word.

## Sending

**`action.name(id, data)` sends, and its promise says only that the answer is on the
page.** It gives no status: "it's more of a dispatcher" (owner). What follows from an
outcome is the render's to send. All three advisers wanted it to be refused when the
server says the action failed; by the teapot rule (`decision-teapot.md`) that is one fact
told in two places, and it was not taken. It is refused only when no answer came.

- **No gate and no queue on calls.** A page that allowed one save at a time made a
  person's Send fail because a draft was being saved behind it; three who wrote features
  on paper each wrote a queue by hand. See `decision-order-and-repeats.md`.
- **Not Datastar's way of sending every signal with every request**: adding a signal
  somewhere else on the page would change what a request carries.
- **Not the browser's own form post.** JavaScript is taken to be on (owner). A `<form>`
  is still written, for Enter, autofill and the browser's checks.
- **Navigation is the developer's**: the address, the back button, whether a query is
  part of a page ("Maybe this is business logic?", owner).
- **No event of the engine's after an answer.** A render that knows what happened sends
  the code to run (`page.run`).

## The swap

**Datastar's, copied, and changed as little as possible** (owner, 2026-12-22). Its rule
keeps what a person typed unless the server's value for that control changed. Idiomorph
writes over typed text unless code is put round it. Not built: a mark on a control whose
text was replaced while a person typed.

## How the page's code is tied to the page

**The build rewrites a copy of the source.** Three other ways were built and given up:

1. The engine matches each piece by its text. A browser turns an escaped brace back
   before the engine sees it, so a product named `{{quantity}}` showed the quantity.
2. The native `onclick` under a policy that refuses it. Chromium reports every such
   attribute as it reads it: 144 errors a load on a large page.
3. The server rewrites each page on its way out. It was sound (4,500 made-up pages and
   70 attacks against Chromium's own reader), and it cost a pass over every page (493 µs
   against 18). The owner: "We can rewrite files."

**Tree-sitter reads the page's JavaScript**, in the framework's own tool (owner,
2026-12-22). It does not know which `let` hides which, so a signal's name may not be
declared again. Turned down: a reader of our own, which a division sign or a pattern
defeats; readers written in Zig, which needed a newer Zig; oxc, for Rust in the build;
one from npm, for Node in every project's build.

**Markers are not signed for each visitor.** Markup that reaches a page unescaped could
name a handler the build compiled. Signing needs a secret and a rewrite of every answer,
for a hole that needs another mistake first, and would not stop it. Each marker's event
and tag are checked, and every action decides for itself who may do it.

## How an answer is ordered

**No number of a commit reaches the browser.** The first design had one on every answer,
to drop older ones. All three advisers found the fault: a save's answer shows what it
read before it saved, two reads of one commit differ, and the count begins again at a
restart. What holds instead: a stream's events are applied as they come, only a stream
draws what it drew, and of two reads of one action the later one counts.

**A page of another build is told so, and reloads nothing by itself**: a reload loses
what was typed, and can repeat for ever.

**The first load**: the page is hidden until the engine has filled it. The server does
not run the page's JavaScript, which would be a second program that reads it, in every
language.

## Another program's components on a page

**A render gives markup, and what is in it is the developer's.** A page may hold an
element that React or Svelte fills: the markup comes from that library's own render to
text, and a script of the project's wakes it. Kissly has no adapter for any of them, so
none can fall behind: "the tenant not the landlord" (owner). The price is that the
developer sets up their own bundler, about 15 minutes once (not measured), which also
says that it should be worth it. Which elements the swap leaves alone: the copied swap
skips one with `data-ignore-morph`, Datastar's own word; the guide does not say so.

## Parked: the server knows a save again

**Parked by the owner, 2026-12-22. Nothing of it is measured, designed or built.**

The trouble: a browser can send a POST twice by itself when a connection closes before
the reply (`decision-divergences.md`), and a person whose answer is lost cannot learn
whether it was saved.

What was said on the way:

- **Trying again is not the framework's.** "Programmatic retries are business logic for
  the developer. Manual retries are a responsibility of the user for activating and a
  responsibility of the developer for communicating with the user" (owner). So no stored
  reply is ever given to a repeat. Both first reviews had recommended that; a second one,
  asked afresh, agreed with the owner.
- **Send once, and read the page again when no answer comes** does not hold: the browser
  repeats by itself, and the read can run before the save that is still waiting.
- **An id made by the browser** goes against the rule at the top.

What was ruled: **one commit for each reference.** The server makes a reference when it
renders the form, signed, tied to the visitor and the action. A second save under a
reference that committed is answered "already done", and the developer's own read
follows. Asked about one, the server can say: committed, still running, or never; and
then it closes it, so that a late arrival is refused.

To settle when it is taken up, in this order: what a row for each save costs in the
save's own transaction (20 to 27% was refused once, `decision-wal-dispatch-crash.md`); how
long a reference lives; by when a save must have started. Until then the guide's way
holds: an id made before the call, a `UNIQUE`, a check of the row.

## Questions nobody has answered

- What a page does when its visitor signs out in another tab. Today a stream ends, and a
  call is answered as the new session.
- Whether a page carries the version it was made from, so that two people who edit one
  record do not write over each other without a word. Today the application does it, with
  a column of its own.
- What redrawing every `{{ }}` costs on a large page: measured on one page of 1,020
  elements only (about 4 ms for an answer).
