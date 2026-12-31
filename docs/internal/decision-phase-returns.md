# Every phase says what happens next

**Every phase says what happens next. Kissly makes it happen. Saying nothing
is illegal** (owner, 2026-12-31).

| Phase | How it says it |
|---|---|
| `route` | returns whom the request is for, or that it is not its own |
| `prefetch` | returns what to read |
| `handle` | returns a status, and lists its saves with `db` |
| `render` | writes what the person sees with `page` |

**So a phase never passes an error up.** It is your code, and only you know what
the visitor should be told. When something goes wrong, the phase says what
happens next all the same.

- The build refuses a `throw` in a phase, and a catch that says nothing.
- A function the phase calls may pass errors as its language likes. The phase
  settles the result.
- `assert` stays, for what can only be a bug. The request fails, nothing is
  saved, and a record is kept.

What it costs: in Rust and Zig, passing an error on is the habit.

## Owed in TypeScript

- [x] The build refuses a `throw` in a phase, and a catch that says nothing
  (`phase_error_escapes`, `phase_catch_silent`, `src/annotation_phase_errors.zig`).
  It reads the phase's own statements. A function written inside the phase or
  anywhere else, and the language's own (`JSON.parse`), may throw: what the
  phase does not catch fails the request at run time. A route that reads a body
  catches the parse and returns `null`; one call for it in every language
  (`req.json()`) is not decided.
- [x] Every action writes its `handle`, if only `return "ok"`: the build refuses
  a sidecar's `[handle]` with no function under it (`handle_left_out`,
  `binding_need_check`), and the SDK's tables hold no null handle. A native
  Zig request's may still be left out.
- [ ] `db.execute(sql, [...], { rows: 1 })` in place of `.expectRows(1)`, as in
  every language.
- [x] A field of `handle`'s answer that Kissly does not know is refused: by the
  build where the handle writes it out (`handle_answer_field_unknown`), by the
  SDK when the handle returns for a spread or a key in quotes
  (`answerFieldsCheck`, `packages/ts/src/answer.ts`).
- [ ] A script's first value is written as it is, `sig name = ${product.name};`.
  The build writes it for JavaScript, since it knows the place. `value(...)`
  goes, in every language (owner).
