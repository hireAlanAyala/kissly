# Decision: order and repeats are the application's

Owner, 2026-12-27.

**Kissly says which call of which page an action is (`ctx.call`). It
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
check of the row in the handler (`../guide/rules.md`). That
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

**Refusing a repeated call in the server**, for the reasons above.

**A page's saves sent one at a time, in the order they were made** (owner,
2026-12-27: skeptical of what it gives for what it costs). The browser would hold
the next save until the one before is answered, at most 64 waiting, and the
server would refuse a number older than the last it took from that page. Claude
and both advisers had chosen this shape. Then three pages, a table, a board and a
drawing, were written with and without it:

| | Without | With |
|---|---|---|
| Runs that showed unsaved work as saved | 0 of 72 | so it gave them nothing they lacked |
| Six quick moves all saved, 300 ms each way | 0.6 s | 3.7 s |
| A refusal behind five saves is seen | at once | 3 s later |

It does not even end the trouble it is for: an earlier answer still draws over a
newer change. And a slow action holds up every one after it.

*The best case for it, which stays true:* two quick saves of one thing can arrive
in the wrong order, and a page written without care keeps the older one and says
nothing. We made that happen by holding the first request back. Such a page sends
one at a time for that thing, and the last value after it, about three lines; or
it does not let the thing be changed until its save is answered
(`../guide/rules.md`, "Two saves that cross").

**An earlier draft of the same, with more**: every request numbered, the server
holding back what came early and dropping repeats, and each event of a live page
numbered so that a page that reconnects goes on where it was. Never ruled on by
itself; it falls with the above. Two reasons more against it: what a server holds
back for clients, strangers can fill; and a live page needs no events kept, as it
is drawn whole again when it reconnects (`decision-live-updates.md`).

**What would open it again:** real pages in which saves that cross do harm
though the guide was followed. If waiting is then too slow, TigerBeetle's next
step is to send together what was made meanwhile, in one request, and never a
server that holds what came early.
