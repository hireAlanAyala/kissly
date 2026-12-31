# Escape hatches: at the edges, and nothing new until people hurt

**Kissly has ways out at its edges and none inside a phase. No new one is
built until people are hurt by its absence** (owner, 2026-12-31).

The owner's worry was the right one: "worse than letting the user shoot
themselves in the foot is being too constrained for the future." The question
was given to three reviewers, who answered apart from the history of Rust, of
Zig and of SQLite. They agreed on every point below.

## Being strict keeps the future open

What is refused can be allowed later. What is allowed can never be taken back,
because somebody's application depends on it. SQLite still supports
double-quoted strings and leaves foreign keys off, 25 years on, because it once
accepted both.

**It only works when the refusal is loud.** A thing that is accepted and
ignored is the worst of the two: people write it, it does nothing, and giving
it a meaning later changes what their code does.

- [ ] So what `handle` returns is closed: a field that is not `status`, `keep`
  or `session` is refused, in every language. Today TypeScript drops it and
  says nothing. Before anyone outside uses Kissly.

## The ways out there are

| Edge | What it can do |
|---|---|
| SQL | whatever SQLite can |
| `page.run` | any JavaScript in the page |
| A worker | any code, for minutes, with the network |
| A program beside the server | anything |

**Never inside a phase**: saves that are whole or not at all, the same answer
to the same request, limits, and what is recorded. Replay, `check` and the
failure record rest on these for everybody. How a marker for leaving a
convention looks: [opting out](decision-opt-out.md). One thing is added to it:
a marker in use is said by `check` and in the failure record, with the promise
it gives up.

## No bag on the context

A place on `ctx` where a developer puts anything in one phase and reads it in
a later one is refused. After a few years nobody can list what is in it, who
wrote it, or whether it was written at all.

**The narrower thing is a good shape and is not built:** a status that carries
named facts to its own page.

```ts
return { status: "sold_out", facts: { product: item.name } };
```

Plain values, written out at the `return`, the same names every time for one
status, read only in that status's part of `render`, and recorded. It would
help: a refund worked out twice from different inputs, a shop's page that can
only say "Insufficient inventory" when `handle` knows which product. But a
shared function does the same today, and no page was found that showed
something wrong. It is built the first time one does.

## How we will know that we are too strict

By the same way round in applications that have nothing to do with each other.
One application's is a preference. Every trial application is counted for: a
variable at the top of a file, `as any`, a worker that calls nobody, the same
calculation copied. The count is looked at, not the complaints.
