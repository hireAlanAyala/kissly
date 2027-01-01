# Escape hatches: at the edges, and nothing new until people hurt

**Kissly has ways out at its edges and none inside a phase. No new one is
built until people are hurt by its absence** (owner, 2026-12-31).

The edges are SQL, `page.run`, a worker, and a program beside the server.

**Being strict keeps the future open.** What is refused can be allowed later.
What is allowed can never be taken back. So a refusal is loud: what Kissly does
not know is refused, never ignored.

**Nothing is put on `ctx` in one phase for a later one.** Nobody could say
what is in it.

**A status that carries data to its page waits.** A shared function does it
today. It is built the first time a real page is wrong without it:

```ts
return { status: "sold_out", facts: { product: item.name } };
```

**We are too strict when applications that have nothing to do with each other
work round the same rule.** One that does has a preference.
