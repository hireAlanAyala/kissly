# Every phase says what happens next

**Every phase says what happens next. Kissly makes it happen. Saying nothing
is illegal** (owner, 2026-12-31).

A phase does nothing itself. It says what should happen, by what it returns or
through what it is given:

| Phase | How it says it |
|---|---|
| `route` | returns whom the request is for, or that it is not its own |
| `prefetch` | returns what to read |
| `handle` | returns a status, and lists its saves with `db` |
| `render` | writes what the person sees with `page` |

An error passed up out of a phase does not say what happens next. It leaves
that to somebody else. The owner: "you're in control of that code. I think
this is actually a feature. I'm not sure that I believe in throwing errors up
and just letting them go wild." The person who wrote the action is the only
one who knows what the visitor should be told, so that is where it is decided.

So when something goes wrong, a phase says what happens next all the same. And
a phase that fails half way has left nothing to undo, because nothing it asked
for has happened yet.

## The rule, for every language

- **What can go wrong is settled inside the phase.** `route` turns the request
  away, `handle` returns a status with a page of its own, `render` says
  something on the page.
- **The build says so when it is not.** A `throw`, a `raise`, or an error
  passed on (`try`, `?`) from the phase itself is refused, in words that say
  what to write instead. So is a catch that says nothing: the visitor would
  get half a page and nobody would know. A `render` that writes nothing at all
  already fails its request.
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

Zig is built this way from the start. TypeScript owes four things:

- [ ] The build refuses a `throw` written in a phase, and a catch that says
  nothing.
- [ ] **Every action writes its `handle`** (owner, 2026-12-31). Today one that
  decides nothing may leave it out, and Kissly answers `"ok"` for it: a phase
  that says nothing. The refusal shows the line to write,
  `export function handle() { return "ok"; }`. The examples, the template and
  `../guide/actions.md` change with it.
- [ ] The rows a write expects become an option of `db.execute`, in every
  language: `db.execute(sql, [...], { rows: 1 })` in place of `.expectRows(1)`.
- [ ] A field of `handle`'s answer that Kissly does not know is refused
  ([escape hatches](decision-escape-hatches.md)).
