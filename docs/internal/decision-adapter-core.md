# What a language adapter is made of

**Decided:** 2026-12-26, by the owner, on the recommendation of a design
session and two advisers who answered the same question apart. Not built
yet: the steps are at the end. It replaces "Sidecar adapter strategy" in
`decision-sidecar-protocol.md` ("No shared libraries, no FFI"), which was
written when the protocol was four frame types.

The owner had said: "I think I'm open to a consistent core and all
adapters written in zig". All three answered: a core in Zig, yes; whole
adapters in Zig, no.

## The rule

**Bytes in and bytes out goes in the core. What builds or reads a value
of the developer's language stays in that language. What runs before the
process starts goes in the build.**

| Job | Where |
|---|---|
| Polling, the hand-off of a slot, CRC, a frame's header, READY, a worker's query turns, a cancelled CALL | core |
| Replay: the same take and answer, over a pipe | core |
| Rows and context into values; parameters and the answer's encoding | language |
| `db`, `page`, `worker`, `action`; the check of a limit at the developer's line, its number generated | language |
| Failures; what a phase is refused at run time | language |
| The handlers' random draws | language, held by the vectors |
| Checks of handlers and SQL; code generation; the files of a fingerprint | build, in Zig, for every language |

- The core owns no thread and never calls the developer's code. The
  language's own loop takes a CALL and gives back one buffer: one or two
  crossings a request, whatever its size. So no exception or panic ever
  unwinds through Zig.
- It is `src/dte/shm_process.zig`, which the simulators and the
  fuzzers already answer with, built as a C library. The same steps
  existed a second time in C, in the TypeScript adapter's native addon;
  Rust would have been a third. (2026-12-31: that C is deleted. The addon
  links the core and calls it, step 2 below.)

## What an adapter is responsible for

**An adapter gives a developer everything Kissly offers, in their own
language, and adds nothing of its own** (owner, 2026-12-31).

- **Everything:** what an action can do in one language it can do in every
  language, under the same name. What an adapter does not have yet it
  refuses in words; it is never quietly missing.
- **Nothing of its own:** no convenience for the language. The test: could
  the developer write it themselves, with the language's own library or a
  few lines in their app? Then it is theirs to write.

**One list holds everything a developer can name** (owner, 2026-12-31): the
calls, the shape of each phase, what a context holds, what a route is given
and what a phase returns. Every adapter is compared with it. A new name goes
to all languages or to none, and an adapter is never the first place it
appears. A language keeps its own way of saying a thing: the case of a name,
how options and "nothing" are written, a type where one has to be named. On
that day about 62 names were in one language only, and the list held a third
of what a developer can use.

First used on the Zig adapter. A small builder for a page's markup was
proposed for it, because Zig has no short way to join strings, and refused:
"I don't think that's our place to do. If anything, rely on them to build
their own helper."

## Why not all of it

- A crossing is not free. One text value made through N-API was measured
  at about 0.7 us, and a trivial read takes about 10 us whole. A list of
  50 rows holds hundreds of values. Moving a CALL's four arguments into
  the C addon once took the server from 70k to 60k requests a second
  (`decision-shm-1rt-protocol.md`).
- An error has to be raised at the developer's line, on the language's
  own stack.
- WebAssembly cannot map another process's memory, so it cannot do the
  one job that must be shared.
- TigerBeetle shares a core for its clients because their protocol is
  hard and stateful, and one crossing carries thousands of records. Here
  only the hand-off is of that kind, and one crossing carries one request.

## Why that part

A mistake in it is a race between processes, and can run a request
twice. Vectors compare bytes; they do not see an order of memory
operations. The rest can be wrong only in bytes, which can be compared.

## How the rest stays the same

- One list of the developer's calls, each SDK compared with it
  (`decision-one-call-shape.md`).
- The numbers and tables generated from the server's declarations, and
  the server's vectors (`packages/vectors/`).
- One driver, in Zig, that sends the same random CALLs to every
  language's adapter over replay's pipe and compares the answers.
  Whether they can be compared byte for byte, or have to be decoded
  first (a number written as text, the order of a signal's names), is
  found out by building it.

## The order

1. The driver, over TypeScript and Rust.
2. The core as a library, and TypeScript on it first (changed by the owner,
   2026-12-30; it said Rust first, and that TypeScript keeps its C if the
   core is slower). It is merged when it is measured to lose nothing, on a
   trivial read, a list of 50 rows, a write, a two-trip read and a worker
   that queries, on x86-64 and ARM64. A slower core is mended: two
   hand-offs are never kept. The steps: `../plans/sidecar-core.md`.
3. Zig on it next.
4. Code generation and the fingerprint into the build, one at a time.
5. Python, Go, Ruby and PHP after that, each measured first: without a
   compiler at run time, reading rows in the language may be slower than
   in an extension.

Rust's own CRC, SHA-256, HMAC and JSON stay as they are written. What is
not to be written there is shared memory, atomics, or polling. Step 2
comes before the first outside person; the rest does not hold up MVP 2.0.

## With it: a whole number JavaScript cannot hold

TypeScript read an integer past 2^53 from a row and rounded it without a
word (`serde.ts`); Rust reads it exactly, and the vector test skipped the
case. The owner agreed (2026-12-26) that it is refused, naming the
column, never rounded.
