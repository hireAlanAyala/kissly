# A phase always returns something normal

**A phase returns an answer of its own, always. It is your code, so you are in
control of it** (owner, 2026-12-31). An error is not passed up out of a phase
for somebody else to deal with. "I'm not sure that I believe in throwing
errors up and just letting them go wild."

This is a feature. The person who wrote the action is the only one who knows
what the visitor should be told, so that is where it is decided.

## The rule, for every language

- **What can go wrong is settled inside the phase.** `route` turns the request
  away, `handle` returns a status with a page of its own, `render` says
  something on the page.
- **The build says so when it is not.** A `throw`, a `raise`, or an error
  passed on (`try`, `?`) from the phase itself is refused, in words that say
  what to write instead. So is a catch that says nothing: the visitor would
  get a blank page and nobody would know.
- **Only the phase itself.** The functions it calls pass errors in whatever
  way their language likes. The phase settles the result once.
- **`assert` stays.** It is for what can only be a bug. It fails the request:
  nothing is saved, the visitor gets Kissly's own page with a reference, and a
  record is kept.
- **What the build cannot see still fails safely.** It cannot know that a call
  will fail on one certain request. That request fails as above.

## Why not a phase that returns errors

A phase that catches at the end, an error wrapped in a function, and Zig
phases that return `!void` were each worked out. An error the developer
expects already has a place: a status, with a page. One they do not expect is
a bug, and code that catches a bug has to guess what went wrong. In the
examples on that day there were 109 refusals, all of them statuses, and no
`handle` that threw.

What speaks against it: in Rust and Zig people expect to pass an error on from
any function, and three of the four who reviewed it would have let Zig do so.
In Zig a crash also ends the program and not only the request.

## Where it stands

Zig is built this way from the start. In TypeScript the build does not refuse
a `throw` in a phase yet.
