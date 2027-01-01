# Opting out: of a convention, never of a guarantee

The owner's rule, 2026-12-26: "We allow opt out on occasion but with a
marker that says I did this intentionally."

## The rule

An application may step outside a **convention** of the framework, now and
then, and the code says so where it happens. It may never step outside a
**guarantee**.

- A convention is our opinion of the best default. An application that
  leaves it is unusual and still correct. Every answer being 200 is one.
- A guarantee is what the rest is built on: writes that are all applied or
  none, the same answer when a call is replayed, bounded work, a file's
  name that points at a finished file. If one application could switch one
  off, its failure records, its tests and `check` would mean nothing.

One exception, made for the whole application and not at a line: whoever
takes another database than SQLite accepts, by name, the guarantees its
adapter skips. A floor stays that none may skip
(`decision-database-adapter.md`, owner, 2026-12-27).

## What a marker must be

TypeScript's `@ts-ignore` is the idea and not the model: it hides every
error on the next line, gives no reason, and stays when the error is gone.

1. **It allows one named thing.** Never "do not check here".
2. **It gives its reason**, and the build refuses it without one, so the
   next person or agent knows it was meant.
3. **It cannot go stale.** When it no longer does anything the build says
   to remove it.
4. **It can be listed.** Every one in a project can be found by its word.
5. **It is a comment line beside what it changes**, as `// match` and
   `// live` are, so it is the same in every language.

6. **Whoever relies on what it gives up is told** (owner, 2026-12-31): `check`
   and the failure record say that it is in use
   ([escape hatches](decision-escape-hatches.md)).

## When one is added

Only when a real application needs it, one at a time, and approved by the
owner each time. There is no general "ignore": twenty small ways out are a
second framework.

## The ones there are

| Marker | Steps out of | State |
|---|---|---|
| `// http <status> <code>: <reason>` | every answer is 200 (`decision-always-200.md`) | approved, not built (`../plans/webhooks.md`) |
