# Money, signing in, other people's rows: the care every level keeps

Read this, at every level, before you build a feature that:

- calls a service that takes or gives back money, or
- signs somebody in, or decides who may do what.

Such a feature gets all six things below. A feature that only keeps rows
that are one person's own, such as a place in a line, gets 2 and 6 and no
more: were it the whole list, a sketch with people in it would be no sketch.

Each is here because of what went wrong in applications built with Kissly:
49 real mistakes, found by attackers.

1. **That part is built one level up.**

   | The level | This part gets |
   |---|---|
   | Sketch | Its rules in `RULES.md`, a test for each, each seen to fail (`level-growing.md`) |
   | Growing | That, and one attack by a new agent, and one mending (`level-serious.md`, steps 2 and 3, once) |
   | Serious | What `level-serious.md` says, with two readers between the actions |

   Why: every tested rule held when it was broken, 76 of 76, and most of
   what got through had no test, 39 of 61. The first attack finds what was
   built wrong; later ones find more and more of what a mending made.
2. **Nothing a page sends decides an amount, who is asking, or whose a row
   is.** Work the amount out in `handle`, from rows. Take the person from
   `ctx.user` or `ctx.visitor`. Ask only for their rows, in the query
   (`sessions.md`, "Who may see what"). Why: 6 of the 34 mistakes that
   builders made trusted what a page sent. One page sent a cost of 0.
3. **A call that moves money carries a key, and the same key when it is
   asked again.** One test asks twice (`outside-services.md`, "It fails,
   and is tried again"; `rules.md`, "Sent twice"). Why: a second charge
   cannot be taken back quietly. Four attacks found none where this was
   kept.
4. **The service says yes, no, nothing yet, or never.** Each has a branch.
   "Not known yet" is never shown as paid, nor as not paid
   (`outside-services.md`). Why: one of the two largest causes, 11 of the
   49, and about 15 of the 49 ended in money.
5. **Sign-in is built as `sign-in-with-a-code.md` and `sessions.md` say**,
   not in a way of your own. Why: builders got its limits wrong twice, and
   a stranger could lock an owner out.
6. **For each kind of row that is one person's own, a test in which
   somebody else tries to see it or change it, and gets nothing.** Why: what
   one person saw of another cannot be taken back. We have no number for this
   one.

Never put a secret in the project. Use the service's test account until the
person says that real payments begin; when they do, say that a higher level
may be due (`level-going-up.md`).

## What the person may leave out, and how

The level does not move this page. An agent never leaves any of it out by
itself.

If the person asks you, in the middle of such a feature, to go faster or to
turn the level down, say once what would be left out and what can then go
wrong, a sentence each. Go on only after a plain yes. Write it in the
history in `AGENTS.md`: what was left out, for which feature, who said so,
the day.

Only 1 and 6 can be left out like this: they are tests and an attack, and
cost time. 2 to 5 are how the code is written. They cost next to nothing,
and stay.

At the end of the task, say what this part got and what it did not.
