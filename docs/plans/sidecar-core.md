# Plan: one core under every sidecar

2026-12-30. Designed, and challenged by the two advisers. Nothing is built, and
nothing of it is needed for the first outside person.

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

- [ ] 1. The control socket leaves `/tmp`, where its name can be guessed and taken
  first, for the data folder, open to its owner only.
- [ ] 2. The tests that are missing, passed on today's code first: an abandoned
  handler; a stray write after the copy; no unplanted mismatch in the real
  server's log; nothing past a call's end reaches a handler; two answers
  swapped; start, stop, cancel and death. Node's newest version beside 22.
- [ ] 3. The Zig process code takes the core's shape, and the abandoned handler
  changes nothing on it.
- [ ] 4. The core as a library, and the transfer test: five million messages
  between separate processes, on both processors, every planted fault caught.
- [ ] 5. TypeScript on the core, still called the way it is today.
- [ ] 6. TypeScript on the new calls: ask for a call, hand back an answer.
- [ ] 7. The checksum removed, some time after 6, if the owner accepts what is
  given up.
- [ ] 8. The library compiled on the developer's machine; the ready-made Node file
  goes. Memory and socket handed to the process, with no names left to guess.
- [ ] 9. The kit, the Zig sidecar, plugins.

Before 5 is merged: old and new are given the same calls, and the answers, the
failures and what the database holds are compared; neither processor loses speed;
and somebody who did not build it has tried to break it.

## Only the owner can answer

1. **A broken native library can still hit an answer in the microseconds before
   the server reads it.** The checksum stops that today (1,000 of 1,000 planted).
   Accept it and remove the checksum, or keep a cheaper check (about 4% on a page
   of 9 KB, reckoned)? Recommended, by both advisers too: accept it. The same
   library can damage the answer earlier, where no check sees it.
2. `decision-adapter-core.md` lets TypeScript keep its own C if the core is
   slower. Recommended: drop that. A slower core is mended, not lived beside.
3. Steps 5 to 7 change what everybody runs. Before the first outside person, or
   after? Recommended: after.
