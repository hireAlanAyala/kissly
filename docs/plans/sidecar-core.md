# Plan: one core under every sidecar

2026-12-30. Designed, and challenged by the two advisers. Steps 1 and 2
are in (#219), step 3 after them (#230), step 4 after that (#231), steps 5
and 6 together (#241), step 7 after them. Step 8 is next. Steps 1 to 7
come before the first outside person.

**One small core in Zig becomes the only code that touches the memory shared with
the server.** TypeScript uses it first and its own C goes; the Zig sidecar comes
next, and plugins on that. It carries out `../internal/decision-adapter-core.md`,
closes the hole in `adapter-kit.md`, and is tried by that plan's kit.

## What the core does

An adapter asks for a call, gets a copy of it in its own memory and a ticket, and
hands back its finished answer with the ticket. It is never given an address in
the shared memory.

- A ticket is used once. A dead one touches nothing, so a handler that was given
  up on can change nobody's answer.
- Checking a ticket and publishing its answer is one step: of two threads that
  finish the same ticket, one is told no.
- **The adapter writes the request's id in its answer, and the core and the
  server both compare it.** The design had the core write it, which would have
  let one person's page go out under another's request.
- The core owns no thread, never calls the language's code, and keeps nothing of
  the adapter's between calls.
- Which call may follow which is written down before the functions are fixed, and
  every wrong order is refused.

Reading rows and building answers stay in each language, as decided.

## The order

Each step can be undone alone.

- [x] 1. The control socket leaves `/tmp`, where its name can be guessed and taken
  first, for the data folder, open to its owner only. (`site.db.sock`. The admin
  socket is its owner's alone and stays in `/tmp`: its clients know a port and no
  folder. Open, for the owner: give them the folder, or have them check who
  answers.)
- [x] 2. The tests that are missing, passed on today's code first: an abandoned
  handler; a stray write after the copy; no unplanted mismatch in the real
  server's log; nothing past a call's end reaches a handler; two answers
  swapped; start, stop, cancel and death. Node's newest version beside 22.
  (Where each is: the changelog. The abandoned handler on the Zig process code is
  on record as tests of today's wrong result, `shm_process.zig`; step 3 turns
  them round. Node 26 has not run on GitHub yet: the first run there is the test
  of the workflow.)
- [x] 3. The Zig process code takes the core's shape, and the abandoned handler
  changes nothing on it. (The calls and which may follow which:
  `../internal/sidecar-protocol.md`, "The core's calls".)
- [x] 4. The core as a library, and the transfer test: five million messages
  between separate processes, on both processors, every planted fault caught.
  (`libsidecar_core.a` and `packages/core/sidecar_core.h`, from
  `src/sidecar_core.zig`; `zig build test-transfer`, and `test-transfer-full` for
  the five million, which GitHub runs on x86-64 and on ARM. The faults and how
  each is caught: `../internal/sidecar-protocol.md`, "The transfer test". The
  header has what steps 5 and 6 need: a region opened by name with the socket
  left to the adapter, a close, frames the core owns, and the two calls for an
  adapter that sleeps in its own loop.)
- [x] 5. TypeScript on the core, still called the way it is today.
- [x] 6. TypeScript on the new calls: ask for a call, hand back an answer.
- [x] 7. The checksum removed, in a change of its own. (Protocol 32. In place
  of days without a mismatch nobody planted: a run of 8 hours on the version with
  the checksum. 0 mismatches in about 217 million messages of real traffic and
  595 million of the transfer test. What is still checked, and what nobody is told
  of now:
  `../internal/sidecar-protocol.md`, "What is checked".)
- [ ] 8. The library compiled on the developer's machine; the ready-made Node file
  goes. Memory and socket handed to the process, with no names left to guess.
- [ ] 9. The kit, the Zig sidecar, plugins.
  The Zig shop moves to the apps' syntax once the Zig sidecar has run a real app and
  stopped changing; until then it is left alone (it carries the speed tests and the
  simulations).

Before 5 is merged: old and new are given the same calls, and the answers, the
failures and what the database holds are compared; neither processor loses speed;
and somebody who did not build it has tried to break it.

## Decided by the owner, 2026-12-30

1. **The checksum goes, and what is given up is accepted.** A broken native
   library in the application's process can, very rarely, change an answer in the
   microseconds before the server reads it, and nobody is told. The checksum
   stopped that (1,000 of 1,000 planted). The same library can damage the
   answer earlier, where no check sees it. It is said in what Kissly promises.
2. **A slower core is mended.** TypeScript does not keep a hand-off of its own.
3. **Steps 1 to 7 come before the first outside person.** 8 and 9 do not hold
   that person up.
