# An essay on primitives: first draft

The owner, 2026-12-28: "we should start a primitives essay. About our
philosophy on primitives." Not on the site until the owner says so. Made in the
order `site/docs/STRUCTURE.md` gives for an essay.

**The belief:** a few small parts that always hold beat a feature for every need.

**What carries it** (the headings, in order): a feature is someone else's
decision; a primitive does one job; few enough to know by heart; put together,
they reach what nobody planned; a new one has to earn its place; more lines, no
surprises.

**Left to other essays:** who owns the rules (Responsibility), repeating
yourself (Check it again), code that runs unasked (Hidden control flow).

**Where it comes from:** `../internal/decision-new-primitives.md` (the bar),
`../internal/decision-one-call-shape.md` (one method, options as data),
`../internal/client-heavy-pages.md` (what it costs).

---

**Title: Small parts**

You run a music studio, and you need a waiting list. Your framework has one. You write `waitlist: true` and go home early.

A month later a band that plays every Friday wants to go first. There's an option for that. Then a band should get an hour to answer before the next one is asked. There's no option for that.

Now you're reading somebody else's waiting list, looking for a way in.

## A feature is someone else's decision

Whoever built that waiting list decided who goes first, how long they wait and what happens when they say nothing. It fits until your business differs from their guess.

Every business differs somewhere. That's usually why customers pick it.

## A primitive does one job

A row remembers. An action decides. A worker calls the outside world. A cron comes back later.

None of them knows what a waiting list is. Each does one thing, the same way every time, and you can say what it does in one sentence. If you can't, it isn't a primitive yet.

## Few enough to know by heart

You can't build well with parts you have to look up. Every extra part is one more to learn, one more to choose between and one more that behaves a little differently.

So the set stays small, and you stop thinking about it.

## Put together, they reach what nobody planned

A row says who is waiting. An action gives the room to the next band and an hour to answer. A cron sees that the hour is over and asks the one after.

That's the waiting list, with your rules in it. The same four parts make a login code, an auction and a reminder. Nobody had to plan for those.

## A new one has to earn its place

When something feels missing, build it with what's there first. Often it was there.

A new part has to do what the old ones can't, and prevent a mistake they let through. Saving a few lines isn't enough. You save them once, and everyone learns the part forever.

## More lines, no surprises

Yes, `waitlist: true` is shorter. It's one line until the day it's wrong, and then it's all of somebody else's code.

Yours is forty lines. You can read them, change them and test them. An agent types them in seconds.

So before you reach for the feature, ask who should decide who gets the room.
