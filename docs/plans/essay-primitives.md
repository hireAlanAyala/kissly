# An essay on primitives: fourth draft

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

**Also the owner's words** (2026-12-28), of the drafts after: "So simple that
it's shocking"; and it is about primitives in general, not about Kissly. Ten
further points were offered and turned down (2026-12-29): only what is above.

---

**Title: Primitives**

Use a few powerful parts. Combine them.

## Big APIs waste your time

More methods mean more choices.

You end up choosing instead of building.

## Solve what everybody has

A primitive solves a problem that everybody has.

The problem never goes away. It comes back in every project, in the same shape.

If only some people have it, it's not a primitive.

## One job, many uses

A primitive has one job. You can use it anywhere.

## The set matters as much

One primitive can't do much alone.

Pick ones that work together. No two should do the same job.

A few that combine well beat hundreds that don't.

## Learn them once

Then build.
