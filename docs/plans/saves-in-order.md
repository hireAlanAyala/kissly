# Parked: a page's saves happen in the order they were made

**Not to be built (owner, 2026-12-27: skeptical of what it gives for what
it costs).** The trial agrees. The board, a table and a drawing were
written with their unsaved state on the element, with this line and
without it:

- Without it, no page showed unsaved work as saved in 72 rough runs. It
  gave these pages nothing they lacked.
- With it, six quick moves took 3.7 s to be saved at 300 ms each way,
  against 0.6 s, and a refusal behind five saves was seen 3 s later.
- It does not end the trouble it is for: an earlier answer still draws
  over a newer change.

What is left without it, and the best case for it: two quick saves of one
thing can arrive in the wrong order, and a page written without care then
keeps the older one and says nothing. We made that happen by holding the
first request back. A page that wants to be safe sends one at a time for
that thing and the last value after it, about three lines on the element
(the trial's `/pattern`), or does not let the thing be changed until its
save is answered. A recipe teaches it.

Look at this again when a real application is hurt by it, and then first
at something smaller that makes nobody wait: the server refusing a save of
a thing when it already has a later one of it from the same page.

Rule 7 below, the server refusing a request it already has, is a question
of its own (a request the network delivers twice) and is parked with it.

What follows is the design as it was.

A person moves a card twice. The first move must never win over the
second, in the database or on the screen, and nobody should have to write
code for it. Not built.

Decided 2026-12-27 by Claude, after a design session and both advisers,
given the same brief. All three chose this shape. It reverses "there is no
gate and no queue" in `client-light-state.md`, "The order of dispatch".

## The rules

1. **The browser sends a page's saves one at a time**, in the order they
   were made. The next leaves when the one before is answered. The page
   shows every change at once, as now. Nothing is declared and nothing is
   new to learn.
2. **Reads do not wait for each other.** A read made after a save waits
   for that save, so that it does not bring back what was there before.
3. **An answer lets the line go on, whatever it says**: a refusal, or the
   framework's "nothing was changed". One full column says nothing about
   the next card.
4. **No answer in 30 seconds stops the line.** That save ends as "not
   known", and those behind it end as "nothing was changed", which is
   true: they were never sent. Nothing is sent again by itself.
5. **At most 64 wait.** One more is refused at once.
6. **Closing the page while saves wait asks the person first**, where the
   browser allows it.
7. **The server never runs a page's older save after a newer one.** It
   keeps the highest number it took from each page, and how that ended. A
   lower number is refused. The same number again is not run, and is told
   how the first ended.
8. **What the server remembers is bounded**: 1,024 pages, 8 for one
   visitor, the longest idle dropped first. A page it does not know is
   taken, or a restart would break every open page. What this leaves: a
   late copy that crosses a restart or a drop may run.

## What it costs

- A save waits for the one before it, also when they have nothing to do
  with each other. Six quick moves took 3.7 s to be saved on a very slow
  line (300 ms each way) and would take about 0.6 s at 50 ms. The person
  sees them at once.
- If that is too slow in real pages, the next step is TigerBeetle's: what
  was made meanwhile leaves together, in one request. Not a server that
  holds what came early: strangers could fill it.
- Two tabs are two people. Their order is the application's to decide.
- A slow action holds the ones after it. Slow work belongs in a worker; a
  file's bytes travel outside the action (`pack.md`).

## Before it is built

- [ ] Try it on the three trial pages with a small wrapper round `action`,
  behind a line that delays, drops and doubles. Count the lines and the
  mistakes (`../internal/client-heavy-pages.md`).
- [ ] After the change that makes a failed save go to `catch`.
- [ ] The simulator: for each page the numbers that ran only rise.
