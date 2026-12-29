# `repl` plays steps, and evaluates no code

Decided with the owner, 2026-12-29.

## The decision

`kissly repl` takes the steps of the test language and nothing else: a person
sends a request, time passes, a worker ends, rows are read. It does not
evaluate an expression of the developer's language, and **the language
adapters expose no REPL of their own to it.**

## The question

Clojure's REPL evaluates any form. Should an adapter offer the same to ours, so
that `priceWithTax(100)` can be typed among the steps?

## Why not

- **What `repl` holds is a list of steps.** That is what lets it be played again after
  an edit, saved as a test and given to somebody else. An expression that
  changes something in the process leaves a state that no step makes again, and
  every answer after it may be one that no visitor could ever get. Lisp's users
  know the complaint, and built ways to throw the whole state away.
- **Steps work in every language with no work.** They go through the engine. An
  evaluator is a part to write for each adapter, outside the guard that keeps
  the clock and chance from an action's phases. Compiled languages, as Rust and
  Zig, have no ordinary one.
- **The languages have it already.** Node's REPL loads a project's file and calls
  its function (below). Ours would be a worse copy.
- **It is not where the mistakes were.** Of 49 real mistakes, two were a plain
  slip in one place. Most were rules that meet, or a service that answered late.

## What it costs

A calculation cannot be tried in `repl`. It is tried beside it:

    npx tsx
    > const p = await import('./src/price.ts')
    > p.priceWithTax(100)
    120

This was tried on a new project, 2026-12-29. A calculation worth keeping gets a
unit test, which `kissly check` runs too.

One action on rows of one's own choice needs no evaluator either: `replay`
writes a recorded call as text, and plays it again as edited.

## What would open it again

The first trial of `repl` by an agent on a real task counts each time the agent
wants to evaluate code, and what for. If it reaches for it again and again, and
the ways above do not serve, this is decided anew, for functions that touch
neither rows nor clock, and with what each adapter would owe.
