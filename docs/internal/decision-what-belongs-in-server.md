# Decision: what belongs in `server.zig`

Owner, 2026-12-26. Built 2026-12-27 (#138, #147).

**`server.zig` is the server's pipeline and is not cut to fit a size.** It is
exempt by name from the limit on a file's size (`src/tidy.zig`), as TigerBeetle's
`replica.zig` is. What belongs in it is said at its top: a request's way from its
connection to a slot, the stages and the edges between them, the transaction, and
how a slot ends.

## Why

The file had been near the 256 KiB limit for weeks. Ten times something was moved
out to make room, and each time the room was used up in one to three days: 34 KB
left on 2026-12-11 and 27 KB were back the next day. The moves were chosen by size,
so nothing said what belonged there.

The limit is about what git carries, not about how long a file may be. The stages
are one state machine: a stage is right only by what the ones before it did, and its
checks can be read only beside its edges.

## The rules

1. **Only the pipeline moves a slot on.** No other file writes a slot's stage or says
   that a dispatch finished its slot (`dispatch_complete`). Before, three files did.
2. **One end of a transaction**, for Zig and for sidecar handlers. They were two near
   copies and had drifted: a Zig mutation that wrote nothing left an empty entry in the
   log. Now an entry is written for a write, a dispatch, a revoke, or a dispatch the
   action completes, and for nothing else.
3. **What leaves the file leaves for what it owns.** The handler processes own their
   state: they say who paired, who ended and whom to kill; the server ends the slots.
4. **A new feature** keeps its state in a file of its own, with its checks and its
   fuzzer. The server gets one field, a line in `tick`, and lines in a stage.

Nothing says that the pipeline may never be divided. What must stay visible in one
place is its order: the tick, the stages, the transaction, and a slot's end, where
everything a slot held is given back.

## What was weighed and not done

- **A budget in `tidy` for each file's growth.** The same wall, every 8 KB (both
  advisers).
- **A file for the connections that wait.** It was four subjects (the queue, the
  deadlines, accepting, answers given without a slot) and had no owner of its own. Its
  only real part is the queue.
- **The shared memory's callbacks moved out.** The tempting cut, 15 KB, and the wrong
  one: they set a slot's stage, so they are half of the state machine.
- **A process's close moved whole.** It ends that process's slots, which is the
  pipeline's. The processes say who ended, and no more.
- **Comparing the compiled code as proof that a move changed nothing.** Noisy. Used
  instead: the moved text compared function by function, the gates, throughput within
  1%, and a few faults planted in the moved code to see the tests stop.

The profiling of batches from May was deleted with the first step; commit 6cf044e has it.

## Open

**Who gets the next free slot.** Four facts say "the next one is theirs"
(`suspended_owed`, `stream_owed`, `mutation_waiting_owed`, `mutation_cron_waits`),
spread over four files. Together they are one decision: nothing that waits may wait for
ever. `cron.zig` and `live.zig` are the same kind of thing and have a model and a fuzzer;
this has none. The adviser who read it called it the likeliest home of the next bug. It
is on every request's path, so a change there is measured first.
