# Where the languages pull against each other

Kissly wants an action to look the same in every language. Each language also
has its own way of doing things, and the two do not always agree. This page says
where they did not, what was chosen and why, so that the next adapter (Blood,
Rattle, Rust) does not argue it again.

Written 2027-01-01, from building the adapter for Zig beside TypeScript's.

## The tension

**The same everywhere** makes one guide, one set of tests and one thing to learn.
An AI that has written one action can write the next in another language.

**Natural in each** makes code that somebody of that language reads without
surprise, and that its own compiler can check.

Push the first too far, and Zig is written like JavaScript. Push the second too
far, and every language is a framework of its own.

## How it is settled

1. **The lifecycle never changes.** Route, prefetch, handle, render; workers and
   crons; the comment above each; the statuses; what is saved and when.
2. **The calls are one list**, `packages/vectors/surface.json`: the same calls,
   the same arguments in the same order, options as one piece of data at the end.
   Only the case of a name changes: `query_all` is `queryAll` in TypeScript
   ([one call shape](decision-one-call-shape.md)).
3. **What is the language's own stays its own**: reading JSON, putting text
   together, memory, assertions, errors. Kissly adds no helper for them.
   A way of writing is refused only when it would break a promise
   ([the adapter rules](../../packages/kit/ADAPTER.md), "whose code it is").
4. **A name must be writable in every language.** If one cannot write it, the
   name is changed for all, not bent for one.
5. **What the developer may count on is the same**, even where the code is not. A
   failed read never looks like a missing row, in any language.

## Where they disagreed

| | TypeScript | Zig | Settled |
|---|---|---|---|
| **Deleting a packed file** | `pack.delete(name, {})`: a function can hold another | Cannot be written: `t.pack` is a function and holds nothing | One name for both: `packDelete`, `t.pack_delete` (owner, 2027-01-01) |
| **A handle with nothing to decide** | Written: `return "ok"` | Written: it returns `.{ .status = .ok }` | The same: every action writes its handle, so what it answers is read in its file |
| **Types** | Worked out from the code | Written at the top of the file: statuses, rows, data | Each as its language does it. The top of a Zig file is longer |
| **Something goes wrong in a lifecycle** | May throw: that request fails | Returns no error. A panic ends the process, and a new one answers the next request | Different inside. The same outside: nothing is saved, and the failure is recorded |
| **Something goes wrong in a worker** | Throws | Returns an error, `!void` | The same meaning: a failed run, and its failed action runs |
| **A worker's read that fails** | Throws, so nothing after it runs | `null` looked like "no such row", so the worker went on | The run ends there. Its process ends with it, as Zig cannot leave a function from outside |
| **Stopping a worker** | `ctx.signal` | None: Zig's http client cannot be stopped from outside | The server ends the run at its time limit, in both |
| **Waiting in a worker** | `async` | Blocks | How much runs at once is the number of worker processes |
| **Memory** | Never seen | A lifecycle is given none to allocate from, and uses a buffer. A worker uses Zig's own allocators | No `ctx.memory`: a worker's process is not the server, and may allocate |
| **Options that are empty** | `{}` | `.{}` | Always written, in both: Zig has no arguments that can be left out |
| **Clock and randomness** | Guarded while it runs | The build refuses what it can see | The same rule. What each can catch differs |

## Still open

- **`kissly check` sees less of a Zig worker.** It can give TypeScript a clock of
  its own. It cannot give Zig one, so a worker that ignores its time limit is not
  found.
- **A plugin is written in Zig, for an application in any language.** So a
  TypeScript application needs two programs beside the server, and its developer
  meets a second language. That was chosen on purpose: one language is what lets
  people pass plugins round ([plugins](../plans/plugins.md)). It is not built.
- **Errors of the build sometimes show TypeScript** to somebody who writes Zig.

## For the next language

Ask these before its first line is written. Each was found late for Zig.

1. Can every name of the list be written in it?
2. What does a failed call look like, and can it be taken for an empty answer?
3. How does a function that fails stop: does it throw, return, or end the
   process?
4. Can a running worker be stopped from outside?
5. What can be left out of a call or an action, and does the build agree?
6. What can its own compiler check, so that Kissly does not have to?

An answer that is "no" goes to the owner when it would change what a developer
writes.
