# One shape for every call, in every language

**Decided:** 2026-12-26, by the owner. Built for TypeScript, with the
list and the comparison below; what the Rust SDK owes is in
`packages/vectors/surface_exceptions.json`, each with its reason, and in
`docs/plans/multi-language-adapters.md`.

The owner:

- "all languages should be about as similar in syntax to how they use
  the framework as possible."
- On one method with its options as data, against a method for each
  option: "we liked the one method and payload data because it's more
  inspired by nvim code".
- "I think I like empty values more than conditional values", then, of
  the rule below: "make that the rule and document it. make sure no
  adapters can break the rule".
- "I think all methods should follow the rule", of the database calls.

## The rule

1. **A call always takes the same arguments.** None is optional, and
   none has a default. What a developer has nothing to say about is
   given empty.
2. **Options are one piece of data, last.** Not more arguments, and not
   more methods.
3. **The same names in every language**, in the same order: the method,
   its arguments, and the words inside its options. The case of a name
   follows the language's own custom.

```ts
page.html(markup, {});
page.html(markup, { append: "#orders" });
page.run(code, {});
page.run(code, { id: ctx.id });
db.execute(sql, [ctx.id], {});
db.execute(sql, [ctx.id], { rows: 1 });
worker.refund_payment(ctx.id, {});
```

What "empty" is written as is the language's: `{}` in TypeScript,
Python and Ruby, `[]` in PHP, `Place{}` in Go, `.{}` in Zig. Rust has
no literal for an empty set of options, so it is a word there; which
one is the owner's to approve.

A key left out of an options value is not an argument left out: `{}`
is a whole value that says nothing. A route's `{ id, data }` stays as
it is.

## Why

- Go, Rust and Zig have no optional arguments. A call that has one in
  TypeScript is written a second way in each of them, and each SDK
  picks its own: Rust's `page.html_at(Place::Append, ...)` came of that.
- A call that always has its options can be given a new one later with
  no call changed.
- One rule to learn, and what is not wanted is seen to be not wanted.

The cost: most calls to `page.html` place nothing (about 69 of the 73
in the example shop and the scaffold), and each is given a `{}`.

An empty selector is refused, never read as "no place". In a language
whose options have zero values, as Go's, `Place{Append: ""}` and
`Place{}` are the same value, and markup would go to the wrong spot
without a word: that SDK has to tell them apart (a pointer, or a
constructor that refuses it) before it ships.

## How no adapter can break it

A rule that is only written down is broken by the next SDK, as this one
was by the second. So:

- **One list of the calls**, `packages/vectors/surface.json`: each
  object a developer is given, its methods, and each method's arguments
  in order. It has no way to mark an argument optional. It is the only
  place a call is added or changed, for every language at once.
- **Each SDK is compared with the list, both ways.** A call missing
  from the SDK, one the list does not have, an argument more or fewer
  or in another order, and an argument that is optional, has a default
  or takes "any number" each stop the gates, naming the call.
- **A language with no comparison stops the gates too**: a directory
  under `packages/` that is an SDK and is not compared is refused, so a
  new one cannot be merged without it.
- **What differs today is named in one list of exceptions**, each with
  its reason. An exception that no longer applies is refused, so the
  list only gets shorter.
- **A developer who leaves the options out is told**, by the build at
  their line, with the call as it should be written, and by the SDK at
  run time for a call the build cannot read.

How it is built:

- The list is written by hand, unlike most of `packages/vectors/`. The
  others are written by the server's code from what it does, and
  committed so that every language can be tested against them. Which
  calls there are is a decision, and nothing in the server says it.
- `src/scripts/surface_check.ts` compares (`zig build test-surface`, a
  gate, and CI's core job). It reads each SDK with the language's own
  compiler: the TypeScript compiler over the package's exports and the
  functions behind them, and rustdoc's JSON on the pinned toolchain.
  Its test plants each violation in each SDK and holds it to what is
  said of it. What each reader cannot see is at the top of its file:
  a macro's arguments in Rust, and what a call does with what it is
  given.
- The build's refusals are `src/annotation_call_shape.zig`, and
  `call_check` in `src/client_build.zig` for a page's own script, whose
  `action.<name>(id, data)` follows the rule too. The refusals at run
  time are `packages/ts/src/arguments.ts` and the engine's `requestOf`.

## The database calls too

Asked whether `db.query`, `db.queryAll` and `db.execute`, which took any
number of parameters in TypeScript, follow the rule, the owner
(2026-12-26): "I think all methods should follow the rule". So the
parameters are one list, always given, as Rust's `params![...]` is:

```ts
db.query("SELECT name FROM products WHERE id = ?1", [ctx.id]);
db.queryAll("SELECT id, name FROM products ORDER BY id LIMIT 50", []);
db.execute("DELETE FROM login_codes WHERE email = ?1", [ctx.data.email], { rows: "any" });
```

A write has options as well, last: `{ rows: 1 }` or `{ rows: "any" }` says how
many rows it changes, and `{}` says nothing, for an `INSERT` of one row. The
rows are not a second call on what the write returns, by rule 2, so
`db.execute` returns nothing. The SDK refuses an option it does not know:
`{ row: 1 }` would leave the write unchecked without a word.

Parameters that are not one list are refused by the build, which shows the call
as it is to be written: a list given as the one parameter `?1` must never be what a
half-changed call means.

The build asks for more than the SDK does: the list is written in the
call, and one made before is spread into it, `[...ids]`. From
`db.query(sql, ids)` it cannot tell a list from the one value the call
was given before, and it must not guess. The SDK takes any list, and
refuses anything else, so a call the build cannot read (a helper given
`db` with no type) is refused when it is made.

Zig handlers write `.{ ... }` for a statement's parameters, which is
the same shape already. The build does not read them.
