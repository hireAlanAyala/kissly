# An essay on primitives: second draft

The owner, 2026-12-28: "we should start a primitives essay. About our
philosophy on primitives." Not on the site until the owner says so.

**How it is written** (the owner, of the first draft): "we don't need to build
up the reader or explain examples. Come at it from a very authoritative point
more than ever." So it departs from `site/docs/STRUCTURE.md` on purpose: no
story and no worked example.

**The belief:** few powerful primitives, and composition. Its opposite is a large
API with its decision fatigue.

**What carries it, in the owner's words:** a primitive is "like a tool that has a
specific job but is versatile"; "equally as important is the chest of primitives
and how they add up together"; it solves "a problem everybody has", and that
problem "is an invariant of the problem space. It's got a rhythm and a pattern".

**The bar for a new one:** `../internal/decision-new-primitives.md`.

---

**Title: Primitives**

We believe in a few powerful primitives, and in composing them.

## A large API is a tax

Every method, option and helper is a decision. Which one? What's the difference? Is this still the right one?

The larger the surface, the more of your day goes to choosing. None of those choices is your business.

## A primitive solves an invariant

A primitive solves a problem everybody has. The problem belongs to the space itself: it was there before your product and it will be there after.

It has a rhythm. It comes back in every application, in the same shape, whatever the application is for. That pattern is the primitive. You don't invent it. You find it.

A problem that belongs to one industry, one customer or one year is a feature.

## One job, many uses

A primitive is a tool. Its job is specific. Its uses are not.

It does that job the same way every time, and it doesn't know what you're building. If its job takes two sentences to say, it's two tools, or it isn't one yet.

## The chest matters as much as the tool

No primitive is good alone. It's judged by what it adds to the others.

They fit together. They're held the same way. No two do the same job, because an overlap is one more decision.

The power is in how they add up. A handful that compose will reach further than hundreds that don't.

## Adding one is the last resort

A new primitive changes the whole chest, for everyone, for good.

So it has to do what the others can't do together, and it has to make software more correct. Convenience is not a reason.

Learn the chest once. Then build.
