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

- A function the phase calls may pass errors as its language likes. The phase
  settles the result.
- `assert` stays, for what can only be a bug. The request fails, nothing is
  saved, and a record is kept.

What it costs: in Rust and Zig, passing an error on is the habit.

## What holds the rule

The rule is held once, for every language, at run time, by what was there
already (owner, 2026-12-31). No build check per language reads a phase for a
`throw` or an empty `catch`: TypeScript had the two for one commit
(`phase_error_escapes`, `phase_catch_silent`), and they were taken out.

| Saying nothing | What happens | Held by |
|---|---|---|
| a `route` returns nothing | the request is turned away as `returned_nothing`, recorded, "its route returned nothing: a path through it ends with no `return`" | `packages/ts/test/route_request_test.ts`, `src/sim_sidecar_failures.zig` |
| a `handle` returns nothing, or no status | the request fails: "handle returned nothing; it returns its status" | `packages/ts/test/sidecar_limits_test.ts`; the build's `handle_return_missing` before it runs |
| a `render` writes nothing | the request fails: "the render wrote nothing on page; every branch of a render writes its answer" | `packages/ts/test/sidecar_limits_test.ts`, `packages/ts/test/items_test.ts` |
| an error escapes | the request fails in the action's name, with a record, nothing saved | `src/sim_sidecar_failures.zig` |

**What this leaves unseen:** a `catch` that hides an error and then answers
`"ok"`. The phase said what happens next, so nothing fails, and nobody is told
that something went wrong.

## Owed in TypeScript

- [x] A route that reads a body catches the parse and returns `null`; one call
  for it in every language (`req.json()`) is not decided. The line that ended
  every render, `throw new Error("unreachable: ...")`, is gone.
- [x] Every action writes its `handle`, if only `return "ok"`: the build refuses
  a sidecar's `[handle]` with no function under it (`handle_left_out`,
  `binding_need_check`), and the SDK's tables hold no null handle. A native
  Zig request's may still be left out.
- [x] The rows a write changes are its option, `db.execute(sql, [...],
  { rows: 1 })`, `{}` when it has nothing to say. Held by the build
  (`write_rows_unstated`, `write_rows_after_call`, `call_argument_left_out`) and
  by the SDK at the call (`writeRefusal`, `writeOptionsRefusal`). Rust owes it.
- [x] A field of `handle`'s answer that Kissly does not know is refused: by the
  build where the handle writes it out (`handle_answer_field_unknown`), by the
  SDK when the handle returns for a spread or a key in quotes
  (`answerFieldsCheck`, `packages/ts/src/answer.ts`).
- [x] A script's first value is written as it is, `sig name = ${product.name};`.
  The build writes the encoder round it, since it knows the place: in the copy
  that runs it is `${__k_signal_value((product.name), "name")}`, the encoder
  imported on the copy's first line from `kissly/build`, which no developer
  imports. `value(...)` is gone from the TypeScript SDK, and the build refuses a
  call of it there with the line to write (`client_sig_value_call`). The part
  every language shares is in `src/client_build.zig` (`sig_arguments`,
  `encode`); a language's reader says how its encoder is called and what brings
  it into a file (`Literal.encoder`, `Literals.prelude`). What a value is, the
  build sees only when it is written in place, `${null}`
  (`client_sig_value_type`); of a name or a call the encoder refuses what is no
  string, boolean or finite number when the page is rendered, in the signal's
  name. Rust and Zig owe it.
