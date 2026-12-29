# What belongs in `server.zig`, and what leaves it

**Done, 2026-12-27**: steps 1 and 5 in #138, steps 2 to 4 in #147. Kept
for its reasons until they are in `../internal/`.

**Approved by the owner, 2026-12-26**, in this order. Where the design
or the review below says otherwise, this list holds.

1. **`server.zig` is exempt by name** from the limit on a file's size, as
   TigerBeetle's `replica.zig` is, so that bytes stop choosing the
   boundaries. What belongs in it: the pipeline, from a connection to a
   slot, its stages, the transaction, and how a slot ends.
2. **Only the pipeline moves a slot on.** Today `server_mutations.zig`,
   `server_workers.zig` and `server_stream_renders.zig` write a slot's
   stage, or say that a dispatch is complete, themselves.
3. **The handler processes become a part that owns its state**: the text
   moves first, and the commit after it narrows what it can touch. It
   says who paired, who ended and whom to kill. The server ends the slots.
4. **One end of a transaction** for Zig and sidecar handlers, before
   `pack` adds its claim. The owner, 2026-12-26: the sidecar's rule for
   both. The log gets an entry for a write, a dispatch, a revoke, or a
   dispatch the operation completes, and for nothing else. Today a Zig
   mutation that wrote nothing leaves an empty one of 80 bytes, from the
   time when the log held inputs. Recovery, replay and live updates pass
   over it, so old logs stay readable.
5. **The batch profiling of May is deleted.** Written with step 1, waits
   for #131.

Dropped: a budget for each file's growth (both advisers: the same wall,
every 8 KB), and a new file for the connections that wait. Its one real
part is a queue written by hand twice, which becomes one queue type.
No rule says the pipeline may never be divided again: what must stay
visible in one place is its order.

Every step changes nothing a developer or a visitor sees, and is held by
the gates, by faults planted in the moved code, and by throughput within
1%. They begin once #131 is merged.

## The design, 2026-12-26

2026-12-26. Design only: nothing changed, built or run. Read from the worktree
`/mnt/ssd/replaceable/tiger_web-audit-43` (branch `idle-connections`, commit a13fc0d4), which holds
both branches that merge first. Line numbers are that file's. Sizes come from a script over the
file's text, so they are good to about 1 KB.

### The one page

**What is wrong.** The file is 261,302 bytes, 842 under the limit, and has been within 12 KB of it
since 17 December. Ten times something was moved out to make room, and each time the room was used
up within one to three days. The moves were chosen by size and by which feature needed room that
day, so nine of the sibling files say in their first comment "its own file because `server.zig` is
near the blob limit". That is why the file keeps filling: nothing says what belongs in it.

**What belongs in it.** The pipeline: the tick, a request's path from a connection to a slot, the
stages, the CALLs out and the answers in, the transaction that commits writes, and how a slot ends.
That is about 211 KB, and it should stay in one file, as TigerBeetle keeps `replica.zig` (565 KB)
whole and exempts it from this same limit by name. What TigerBeetle moves out of the replica is
never "functions that take the replica": it is parts that own their state (journal, clock, grid,
client sessions), each tested alone.

**The parts that are not the pipeline, and are still in the file** (about 45 KB):

| Part | What it owns | Size | Goes to |
|---|---|---|---|
| Sidecar processes | who is paired, who may pair, whose kill is asked | 28 KB | `server_processes.zig` (exists, 33 KB) |
| Connections that wait | the queue for a slot, deadlines, accept, the answers given without a slot | 15 KB | new `server_connections.zig` |
| Each part's own checks | the workers' and the streams' invariants | 4.5 KB | `server_workers.zig`, `server_stream_renders.zig` |

**The order.** Each is one commit that moves text and changes nothing else.

1. Sidecar processes. 261 KB to about 233 KB. **This gives `pack` its room and goes first**, as
   soon as `idle-connections` is merged. It is the move `pack.md` and `mvp-2.md` already assume.
2. `pack`'s work on the commit path can start.
3. Connections that wait. To about 218 KB. Before `pack` reaches connections (its step 3).
4. The parts' checks. To about 213 KB.
5. Two small repairs: one function for "this slot is done" (today written out in five places, two
   of them in another file), and the comments that still describe a migration finished in May.
6. A budget per large file in `tidy`, so growth is seen 8 KB at a time and not at the wall.

**What is not moved:** `tick`, `commit_dispatch` and every stage, the functions that send a CALL
and take its answer, both transactions (Zig handler and sidecar), `cancel_slot` and
`pipeline_reset`, the drain, the fields and their comments, `init` and `wire_sidecar`.

**How each move is shown to change nothing:** the moved text matches line for line; the write
ledger and the memory snapshot do not change; the compiled functions are the same size; seeded
simulation and fuzz runs give the same transcript and the same log; `compare` for throughput.

**Choices that need a ruling**

1. *Cut further, or exempt?* After the three moves the pipeline has about 45 KB of room, which at
   this month's rate is weeks. **Recommended:** rule now that the pipeline is not cut again; when
   it alone reaches the limit, `server.zig` is exempted in `tidy` by name, as TigerBeetle does.
   Not recommended today: 45 KB in the file is not the pipeline's, and should leave first.
2. *Does the process's close move whole?* It ends that process's slots, so `cancel_slot` becomes
   public. **Recommended: yes.** Siblings already reset slots themselves, which is worse.
3. *Does a request's admission (5 KB) move with the connections?* **Recommended: no.** It is the
   first step of a request's path. `pack`'s own admission goes in its own file, one line here.
4. *The budget in `tidy`.* **Recommended: yes.**
5. *After `pack`: make the sidecar processes a part with its own state and its own fuzzer?*
   **Recommended: yes, as a design of its own.** It decides which process a kill reaches.
6. *Delete the batch profiling experiment from May (3.7 KB)?* **Recommended: yes**, if batching is
   put off. It is a small change of behaviour, so it is yours.

**Least sure of:** whether the compiled code comes out identical enough to compare mechanically
(not tried); how much room `pack` needs in this file (its plan gives no number; I assumed under
10 KB); and whether "who gets the next free slot" should become a part of its own (section 2.7).

---

### 1. The facts

#### 1.1 Size, and how it got there

`server.zig` at each commit (first-parent history, bytes):

| Date | Commit | Size | What happened |
|---|---|---|---|
| 12-05 | cdf61035 | 202,337 | |
| 12-10 | e12220b3 | 241,974 | |
| 12-10 | c20f7e92 | 213,715 | reading a sidecar's answer moved to `sidecar_answer.zig` (28 KB) |
| 12-10 | dc143f2b | 203,314 | prefetch parameters moved to `prefetch_params.zig` (10 KB) |
| 12-11 | 15e386ce | 247,130 | 44 KB back in one day |
| 12-11 | 9807b49a | 213,260 | workers and crons moved to `server_workers.zig` (34 KB) |
| 12-12 | 668f863e | 240,281 | 27 KB back in one day |
| 12-17 | 49b399e4 | 260,382 | at the limit |
| 12-23 | 4c6781ed | 250,909 | six kill functions moved to `server_processes.zig` (9 KB) |
| 12-24 | 0442b48f | 257,004 | 6 KB back in one day |
| 12-25 | 7b7e1ced | 251,250 | prefetch moved to `server_prefetch.zig` |
| 12-25 | 1e23d032 | 261,259 | at the limit again |
| 12-26 | a13fc0d4 | 261,302 | now |

The file is 5,242 lines; 1,794 of them (115 KB, 44%) are comments.

#### 1.2 The parts already moved out

Two kinds, and they have aged differently.

**Parts that own their state and do not know the server.** Each has tests or a fuzzer of its own.

| File | Size | State it owns |
|---|---|---|
| `sidecar_answer.zig` | 74 KB | what a sidecar answered, read into a slot (`SidecarAnswerType(App)`) |
| `live.zig` | 75 KB | the streams' bookkeeping (`live_fuzz.zig`) |
| `cron.zig` | | the crons' schedule (`cron_fuzz.zig`) |
| `pending_dispatch.zig` | 41 KB | the workers' pending index |
| `worker_dispatch.zig` | 97 KB | the worker region (`worker_dispatch_fuzz.zig`) |
| `failure_record.zig` | 82 KB | the failure record (`failure_record_fuzz.zig`) |
| `response_pool.zig`, `connection_bounds.zig`, `revocations.zig`, `prefetch_params.zig` | | each its own |
| `MutationQueueType` in `server_mutations.zig` | | the queue of mutations, with a test |
| `SupervisedTableType` in `server_processes.zig` | | the table of started processes |

**Functions that take the whole server** (`ServerXType(App, Server)`, called as
`X.name(server, ...)`):

| File | Size | Since | Tests of its own |
|---|---|---|---|
| `server_workers.zig` | 80.8 KB | 12-11, moved | 0 |
| `server_failures.zig` | 42.1 KB | 12-12, written there | 0 |
| `server_streams.zig` | 35.3 KB | 12-11, written there (takes `Connection`, not the server) | 0 |
| `server_processes.zig` | 33.1 KB | 12-23, 9 KB moved, the rest written there | 0 |
| `server_stream_renders.zig` | 27.6 KB | 12-23 | 0 |
| `server_mutations.zig` | 23.9 KB | 12-26 | 1 (the queue) |
| `server_answers.zig` | 20.6 KB | 12-23 | 0 |
| `server_prefetch.zig` | 12.0 KB | 12-25 | 0 |
| `server_files.zig` | 5.4 KB | 12-24 | 0 |

Together 280.7 KB. With `server.zig`, "the server" is 542 KB in ten files.

**What went well.** The moves were clean: 9807b49a and 4c6781ed each say the moved text differs
only in `pub` and in how one moved function calls another, and nothing was reverted. The first
kind of part kept growing healthily in its own file (`sidecar_answer.zig` from 28 KB to 74 KB with
a fuzzer).

**What did not.**

- Room was used up in one to three days every time (table above). A move by size buys days.
- The second kind has no test of its own in nine files. It is tested only through the whole server.
- Each move made private functions public: `server.zig` has 35 `pub fn`, and the siblings call
  `slot_index` (10 times), `ready_channel` (5), `pipeline_reset` (4), `acquire_idle_slot` (4),
  `respond` (4), `commit_dispatch_resume` (2).
- Siblings now write the pipeline's own control state. `server_stream_renders.zig:419` and `:463`
  set `commit_dispatch_completed` and call `pipeline_reset`; `server_mutations.zig:281` and
  `server_workers.zig:1552` reset slots. Section 2.1 says why this one is an accident.
- `CLAUDE.md`'s file table is behind (`mvp-2.md:70`).

#### 1.3 What was already decided

- `docs/plans/mvp-2.md:65-67`: "The next change to need room starts by moving the sidecar socket's
  callbacks to `server_processes.zig`, in a commit of its own."
- `pack.md` (worktree `framework-audit-50`, line 271), step 2: "the commit path (not `server.zig`:
  its move to `server_processes.zig` comes first)".
- 4c6781ed kept `sidecar_kill_take` and `sidecar_kill_waits` on the server on purpose: `main.zig`,
  the fuzzers and the simulation call them as its methods, and `tick`'s check pairs with them.
- `decision-runtime-topology.md`: one staged pipeline for both runtimes; one re-entrancy guard on
  the server. Nothing in `docs/internal` or `docs/plans` decides how the file is divided beyond the
  two lines above. `server_processes` appears nowhere else.

#### 1.4 What TigerBeetle does

`src/vsr/replica.zig` is 565,736 bytes and 12,355 lines: `tick`, every `on_*` message handler,
every `commit_*` stage and every timeout, about 106 fields. `src/tidy.zig:1316` exempts it from the
256 KiB limit by name (`continue; // :-)`), and `state_machine.zig` (207 KB) on the next line.

What sits beside it in `src/vsr/` are parts with state of their own and an interface: `journal.zig`,
`clock.zig`, `grid.zig`, `grid_scrubber.zig`, `client_sessions.zig`, `client_replies.zig`,
`superblock.zig`, `sync.zig`, `routing.zig`, `repair_budget.zig`. The replica holds one field for
each and drives it. There is no file of functions that take `*Replica` (`replica_format.zig` and
`replica_reformat.zig` are separate procedures; `replica_test.zig` is tests).

Why whole (supposed, from its shape and TIGER_STYLE's "centralize control flow" and "centralize
state manipulation"): the handlers and stages all read and write the same fields, and the
correctness of one depends on the order of the others. A cut would move text without making an
owner. The limit itself is in a test called "no large blobs": it is about what git has to carry,
not about how long a source file may be.

So the shape Kissly has used nine times has no precedent there. That is not a reason to undo it:
grouping by subject with a header that explains the subject is worth having. It is a reason not to
expect it to stop the filling, and not to do it to the pipeline itself.

### 2. Who owns what

Sizes are of what is still in `server.zig`.

#### 2.1 The pipeline (stays; about 172 KB of functions, 39 KB of types and fields)

**State:** `pipeline_slots`, `pipeline_slot_memory`, `handlers`, `handle_lock`,
`commit_dispatch_entered`, `commit_dispatch_completed`, `draining`, `drain_again`,
`drain_pass_depth`, `sidecar_next_request_id`, `call_rows`, `wal`, `wal_scratch`,
`wal_record_scratch`, `native_dispatches_buf`, `tick_count`; the `PipelineSlot` type (367-553,
10.7 KB); `CommitStage`, `CancelOutcome`.

**Invariants:** a slot moves through its stages forward only (`commit_dispatch`'s bound of 12);
one dispatch on the stack; the drain is a loop, never nested; `handle_lock` is free between
dispatches; a slot's memory is its own for the server's life; a slot that ends gives back
everything it held.

**Functions:**

| Group | Lines | Size |
|---|---|---|
| The loop: `init`, `wire_connections`, `deinit`, `tick`, `poll`, `poll_sidecar`, `update_time`, `wait_next`, `log_metrics` | 906-1017, 2277-2432, 4768 | 13.0 KB |
| A request's start: `on_connection_ready`, `request_take`, `request_admit`, `respond`, `responded`, `try_dispatch`, `dispatch_request` | 1018-1279 | 13.0 KB |
| A CALL out: `dispatch_native`, `dispatch_sidecar`, `first_call`, `dispatch_sidecar_slot`, `try_dispatch_1rt_slot`, `send_combined_for_slot`, `send_route_prefetch_for_slot`, `native_route`, `send_handle_render_for_slot` | 1280-1820, 3849 | 27.7 KB |
| An answer in: `poll_shm`, `shm_on_frame`, `shm_on_broken`, `answer_broken`, `answer_frame`, `shm_on_success`, `shm_route_result`, `shm_on_rerouted`, `shm_on_route_declined` | 1821-2085 | 14.9 KB |
| The stages: `commit_dispatch`, `commit_dispatch_resume`, the drain, `commit_route`, `commit_prefetch`, `commit_render`, `encode_and_respond`, `commit_execute_route_prefetch`, `commit_render_sidecar` | 2641-2897, 3200-3357, 3786, 4125 | 30.0 KB |
| The transaction: `commit_handle`, `native_handle_refused`, `append_writes_to_wal`, `commit_execute_writes`, `slot_execute_sql_and_wal`, `slot_append_wal`, `session_committed` | 2898-3199, 3539-3785, 4886-4926 | 28.1 KB |
| Reading an answer into the slot: `parse_combined_result_into_slot`, `page_refused`, `page_buffer_reserve`, `parse_route_prefetch_result_into_slot` | 3358-3522 | 8.4 KB |
| A slot's end: `failure_count`, `cancel_slot_work_end`, `cancel_slot`, `pipeline_reset` | 3933-4124, 4222 | 14.5 KB |
| Its checks: `invariants`, `invariants_slot_kind`, `invariants_response_pool` | 4962-5062, 5153-5241 | 9.7 KB |
| Small helpers: `operation_context`, `slot_index`, `acquire_idle_slot` and others | 2433-2640 | 6.0 KB |
| The server's face to its owner: `sidecar_any_ready`, `ready_channel`, `sidecar_kill_waits`, `sidecar_kill_take`, `wire_sidecar`, `wire_sidecar_test` | 843, 2210-2276, 2527, 4617 | 8.4 KB |

**Crossings.** `cancel_slot` and `pipeline_reset` call into every part: `Processes`
(`sidecar_answer_violated`, `terminate_sidecar_connection`), `Failures` (`slot_failed`), `Workers`
(`submitted_let_go`, `cron_run_end`), `StreamRenders` (`stream_release`,
`stream_first_render_failed`), `Mutations` (`leave`). **This crossing is real.** A slot holds
something from each part (the turn, a bus slot, a large buffer, a stream's place, a pending
dispatch), and its end is where each is given back, in one order. It is the reason those two
functions stay.

The other direction is the accident. "This dispatch finished its slot" is
`commit_dispatch_completed = true` then `pipeline_reset(slot)`, and it is written out in
`encode_and_respond`, `commit_render_sidecar`, `commit_route`, `cancel_slot`, and twice in
`server_stream_renders.zig` (419, 463). The flag is the pipeline's, read by `commit_dispatch`'s
`defer`; another file sets it. One function in `server.zig` (`slot_complete`) should be the only
writer. (Step 5.)

**Shape:** it is the server's state machine. It does not become a part the server drives; it is
what does the driving.

#### 2.2 Sidecar processes (moves; 23.9 KB of functions and the 4.7 KB `SidecarChannel` type)

**State:** `sidecar_channels`, `sidecar_kills`, `supervised`, `stop`; and it is the user of
`sidecar_bus`. `sidecar_bus_wired` stays a server fact, read everywhere.

**Invariants:** a READY pairs only a process the owner started, from that process's own group; ids
are distinct among the ready; a worker process and a request process are never the same; at most
one kill asked per connection, and every kill is taken before the next tick; channel `i` is bus
connection `i`.

**Functions that move:** `sidecar_on_frame` (4309), `sidecar_on_ready_frame` (4351),
`sidecar_ready_refused` (4420), `sidecar_role_ready_count` (4495), `sidecar_process_distinct`
(4507), `sidecar_on_close` (4531), `timeout_sidecar_response` (4653), `channel_of_process` (4693),
`sidecar_any_connection_in_handshake` (866), `all_sidecar_slots_stuck` (1489), `channel_index`
(2571); the `SidecarChannel` struct and its design history (30-105), with an alias left in
`server.zig` for the files that name `server_file.SidecarChannel`.

**Stay on the server** (its face; `main.zig`, the fuzzers and about 30 simulation tests call them as
methods): `sidecar_any_ready`, `ready_channel`, `sidecar_kill_take`, `sidecar_kill_waits`,
`wire_sidecar`. `wire_sidecar` also carries five lines of the write ledger, which then do not
change.

**Crossings.**

- `sidecar_on_close` cancels the slots of the process that ended and drains. Real: a process's end
  ends its requests. It needs `cancel_slot`, `CancelContext` and `drain_after_dispatch` public.
- `timeout_sidecar_response` reads the bus's `overdue` and a slot's stage, and tells `Failures` and
  `StreamRenders`. Real: the time limit is on a CALL, and what it ends is a process.
- `cancel_slot` on a violation asks `Processes` which process to end. Real.
- `sidecar_on_ready_frame` calls `Workers.held_release`. Real: a new process may record what the
  old could not.
- `invariants_workers` (5063) reads `sidecar_channels` and `supervised`. An accident of where the
  check was written; it goes with the workers' checks (step 4).

**Shape.** Functions that take the server, for this move: it is a move of text and has to stay one.
After `pack`, this is the best candidate in the file for a part with its own state. The three
fields are written by nobody else once the move is made (`server_workers.zig` reads
`sidecar_channels` once). "May this READY pair" is a pure decision over the channels, the table of
started processes, the READY and the peer's credentials. "Whose kill is asked, once, and taken
before the next tick" is pure bookkeeping. A `SidecarProcesses` struct with those two as methods
and a small model fuzzer (ids started, ready, asked killed, reaped, in any order) would test,
without a server, the rule that a kill reaches only the process meant. Today only the simulation's
harness tests it. What needs the server stays as glue: cancelling slots, the workers of an ended
process, giving back shared memory at the reap.

#### 2.3 Connections that wait, and answers given without a slot (moves; 15.3 KB)

**State:** `connections_used`, `connections_limit_logged`, `listen_fd`, `suspended_head`,
`suspended_tail`; it reads `bounds` and `cross_site_refusals`.

**Invariants** (`invariants_waiting`, 4927): a connection is in at most one of the queue for a slot,
the queue for the mutations' turn, or a slot; head and tail are null together; nothing waits past
its deadline.

**Functions that move:** `maybe_accept` (2387), `suspend_connection` (2086), `resume_suspended`,
`suspended_dispatch`, `suspended_pop` (2113-2148), `on_connection_stream_sent`,
`on_connection_close`, `connection_closed` (2149-2209), `stream_sent` (1118),
`request_deadline_check`, `deadline_passed`, `waiting_expire` (4707-4767), `unmapped_respond`,
`unmapped_response`, `failure_respond` (4809-4885), `invariants_waiting`.

**Stays** (ruling 3): `on_connection_ready`, `request_take`, `request_admit`, `respond`,
`responded`, `try_dispatch`, `dispatch_request`. They are the order of a request before it has a
slot (a file first, then the cross-site check, then who is asking, then a slot or the queue) and
after its answer is sent (the next request in the buffer). `respond` runs for every request.

**Crossings.** `Mutations` reads `suspended_head` and writes `suspended_owed`
(`server_mutations.zig:213, 417`); `StreamRenders` reads it and writes `stream_owed` (489-502);
`drain_pass` reads both. See 2.7: this is one decision spread over three files.
`request_deadline_check` also cancels slots that wait for the turn: real.

**Shape:** functions that take the server.

#### 2.4 Mutations (already out)

`mutation_turn`, `mutation_queue`, `mutation_cron_waits`, `mutation_waiting_head/tail`,
`mutation_waiting_owed`. The queue is already a part of its own with a test; the rest is glue.
`server.zig` still reads `mutation_turn` and `mutation_queue` in the transaction, as assertions
that the slot committing is the first in the queue. Real, and cheap. Leave.

#### 2.5 Workers and crons, streams, failures (already out)

`pending_index`, `cron_schedule`, `worker_dispatch`; `live`; `failures`, `failure_development`,
`assertion_stop`. Each has its state in a part that is fuzzed alone, and a glue file. The crossing
from `server.zig` is at the transaction (`pending_index.resolve`, `add_dispatches_to_pending`,
`Failures.call_done`) and at a slot's end. Real. Leave. `server_workers.zig` at 81 KB is the
largest sibling and worth watching (step 6).

#### 2.6 The checks (4.5 KB moves)

`invariants_workers` (5063, 2.5 KB) checks the pending index, the worker region and the channels:
it belongs to `Workers`. `invariants_streams` (5111, 2.0 KB) belongs to `StreamRenders`.
`Mutations.invariants` is already with its owner. `invariants`, `invariants_slot_kind` and
`invariants_response_pool` check slots against each other and against connections: the pipeline's.

#### 2.7 Who gets the next free slot: a part that does not exist yet

Four flags say "the next one is theirs": `suspended_owed`, `stream_owed`, `mutation_waiting_owed`,
`mutation_cron_waits`. They are set and read in `server.zig` (`drain_pass`, `suspended_dispatch`),
`server_mutations.zig` (`waiting_may_start`, `waiting_start`), `server_stream_renders.zig`
(`stream_rerender_try`) and `server_workers.zig` (`submitted_held`, `cron_try_start`). Together with
the two queues of connections, the queue of mutations and the turn, they are one decision: of
everything that waits, what runs next, such that nothing waits for ever. That is the same kind of
thing as `cron.zig` and `live.zig`, which are fuzzed against a model. Today it is tested only
through `mutation_turn_fuzz.zig` and the simulation.

Not now. It was rewritten two days ago (#108), it is on the path of every request so any boundary
there has to be measured, and it would not be a move. I name it because it is where I would look
next, and because I am not sure it is a real part and not four flags that happen to rhyme.

### 3. What must stay together

A reader has to be able to see these orders in one place.

1. **A tick** (2311-2359): the bus, accept, the clock, changes from outside, the waiting mutations,
   the queue for a slot, the CALLs' time limit, the requests' deadline, the poll, the workers'
   deadlines, the streams, the failures. One function, eighteen calls.
2. **The stages and their edges.** `commit_dispatch`'s switch, each `commit_*`, and with them the
   functions that leave a stage for a wait (`send_*_for_slot`) and come back from one
   (`shm_on_success`, `shm_route_result`, `shm_on_rerouted`). The last group looks like "the shared
   memory's callbacks" and is the tempting cut, 15 KB. It is the wrong one: those functions set
   `slot.stage` and call `commit_dispatch_resume`. They are half of the state machine. The frame
   building is already out (`sidecar_dispatch.zig`), and so is the reading (`sidecar_answer.zig`).
3. **The transaction**, both of them: begin, the SQL, the log entry prepared and written, the
   commit, the log told, the mutation's time recorded, the session, the pending index, the lock
   given back, the call recorded. `commit_handle` for a Zig handler; `commit_execute_writes`,
   `slot_execute_sql_and_wal` and `slot_append_wal` for a sidecar. `pack`'s claim goes inside
   both. They are near copies, and that is a separate question that should not be mixed into this.
4. **A slot's end:** the failure's line and record, the count, the work's end, the reset, the
   client's answer, the violator's connection, the drain (`cancel_slot`, 3990), and what a reset
   gives back (`pipeline_reset`, 4222).
5. **The drain** (2727-2773): the turn first, then an overdue stream, then one waiting connection.
6. **The fields and their comments** (564-825). They are the list of what the server is.

### 4. The moves

Each is one commit on a quiet `main`, after `idle-connections` is merged.

| # | Commit | `server.zig` after | Other files after |
|---|---|---|---|
| | now | 261.3 KB | |
| 1 | Sidecar processes: the socket's callbacks, the time limit, `SidecarChannel` | about 233 KB | `server_processes.zig` 33 to about 61 KB |
| 2 | (`pack` step 2 starts: the commit path) | | |
| 3 | Connections that wait | about 218 KB | new `server_connections.zig`, about 17 KB |
| 4 | The workers' and streams' checks | about 213 KB | `server_workers.zig` 83 KB, `server_stream_renders.zig` 30 KB |
| 5a | `slot_complete`: one writer of `commit_dispatch_completed` | same | |
| 5b | Comments: the notes of the May migration (662, 677, 706-713, 2597-2603, 3915, 4119) say what is true now; `SidecarChannel`'s history to `docs/internal` | about 211 KB | |
| 6 | The budget in `tidy` | | |

Move 1 gives `pack` 28 KB and goes first. Move 3 has to land before `pack` step 3, which adds to
connections and admission; that code then goes into `server_files.zig`, `server_connections.zig`
or a file of `pack`'s own, with one line in `request_take`.

#### What shows a move changed nothing

In order of how much each proves for its cost.

1. **The text.** A script over the commit's diff: every removed line appears among the added
   lines once `pub`, indentation and the call form (`server.name(` and `Part.name(server, `) are
   normalised, and what is left over is listed in the commit message. The two earlier moves said
   this in words; this makes it checkable.
2. **The write ledger** (`src/write_ledger.txt`, a gate). It names every large fixed write by
   function. Moves 1 and 4 move none of the functions it names (`init`, `wire_sidecar`,
   `wire_connections`, `tick`, `poll_shm`, `request_take`, `commit_dispatch`), so the file must not
   change at all. Move 3 moves `failure_respond`: exactly one line changes its name, with the same
   size and count.
3. **The memory snapshot** (`src/memory_snapshot_test.zig`, a gate). No field moves, so
   `@sizeOf(Server)` and every number in it stay.
4. **The compiled code.** Build for production with `-Demit-llvm-ir` before and after
   (`decision-bounded-work.md:50` has the command). Compare the two files with the moved
   functions' names mapped and the debug lines removed; failing that, compare the size of every
   function in the binary as a list. I have not tried this and do not know how clean it comes out:
   the order of functions may change, and with it what is inlined where.
5. **Seeded runs.** The same seed before and after for `zig build test-sidecar`,
   `fuzz -- mutation_turn <seed>` and `fuzz -- sidecar_answer <seed>`, at `--log-debug`. The moved
   files log under the server's scope already, so the transcript should be the same byte for byte,
   and where a run writes a log file its last checksum (the entries are chained) says the same
   writes committed in the same order. I have not checked that two runs of one seed print the
   same today; that is the first thing to confirm.
6. **Throughput:** `zig build scripts -- compare`, by hand, per move. Counting instructions for a
   fixed number of requests (`perf stat`) is a cheap second number for a pure move, where the count
   should not change; the decision that rejected it was about a different kind of loss.
7. **The gates.**

### 5. The cost

**Compile time:** none. The server is one compilation whatever the number of files.

**Throughput:** a call across files is the same call. Moves 1 and 4 are off the request's path
(process lifecycle; checks that run only in builds that verify). Move 3 leaves `respond` and
admission where they are; what moves runs when a request waits or fails. Where a boundary would
not be free:

- A part that returns its decision as a value for the server to switch on adds a branch and
  perhaps a copy for each call. Nothing in a cold part. On every request (2.7) it must be measured
  before a pull request.
- Folding fields into a struct of their own (2.2, later) changes `Server`'s layout and so which
  fields share a cache line. The memory snapshot shows the size; `compare` shows the rest.
- The bus's callbacks are calls through a pointer today and stay so; only the function named in
  `wire_sidecar` changes.
- A move changes the order of functions in the compiled module, which can change inlining. I expect
  nothing measurable, and `compare` is there to say so.

**Conflicts.** Git does not carry a change into a function that has moved to another file: any
branch that edits a moved function has its edit applied by hand afterwards. Against
`github/main` today: `idle-connections` (6 commits, touches `server.zig` in 5 lines) merges first;
`live-check-cost` touches `server_stream_renders.zig` in 4 lines, which only step 4 meets;
`statement-cache` and `sim-equals-production` touch no server file. So the cost is low this week
and is highest for `pack`, which is why move 1 goes before its step 2 and move 3 before its step 3.
The 89 remote branches that show as unmerged look like leftovers of squashed merges; I checked the
five that have worktrees ahead of `main`, not all 89.

### 6. What keeps it from filling again

1. **A sentence that says what the file is for**, at its top: the pipeline, and the list in
   section 3. A function that is on none of those orders does not go in. This is what was missing;
   "near the blob limit" is not a reason a reviewer can apply.
2. **Where new things go.** A feature's state is a struct in a file of its own, with its
   `invariants` and its test or fuzzer, and the server gets one field. Its glue goes in that part's
   `server_<part>.zig`. `server.zig` gets a field, a line in `tick`, and lines in a stage. `pack`
   is the first to be held to it.
3. **A budget in `tidy`.** A table of the files over 128 KiB with a budget each, a few KB above
   its size today (`server.zig` 220 KiB after the moves; `storage.zig` is 204 KB and is the next
   to meet the limit; `protocol.zig`, `supervisor.zig`). Over its budget fails the gate; raising a
   budget is a line in the same commit with its reason. This is the rule the write ledger already
   follows: raising a limit shows its cost in the commit that raises it. The wall at 256 KiB
   becomes a slope someone looks at every 8 KB.
4. **History out of the source.** Comments say what is true now and why; how it got there goes to
   `docs/internal`, which is what that directory is for.
5. **The ruling on the core** (choice 1). Without it, the next time the file is full someone will
   cut the stages from their edges because it is the largest thing left.

### 7. Least sure of

- **The compiled-code comparison** (section 4, item 4). Not tried. If it is noisy, the proof rests
  on the text, the two gates and the seeded runs, which I think is enough for a move of text.
- **`pack`'s need in this file.** Its plan gives lines in total, not for `server.zig`. If step 2
  needs more than about 10 KB here, that is a sign its code is going in the wrong file, not that
  more must move.
- **Whether seeded runs print the same twice.** Assumed from the design; to be confirmed before
  it is used as proof.
- **The scheduler of 2.7.** It may be the most valuable part to make real, or it may be nothing.
- **How long 45 KB lasts.** "Weeks" is drawn from seventeen days in which the file took back 9 to
  44 KB within days of each move. If the rule in 6.2 holds, it lasts much longer.
- **The sizes**, to about 1 KB each; the growth at call sites is an estimate.
- **Ruling 3.** Admission could as well move with the connections. I kept it for the reader who
  starts at `on_connection_ready` and wants the next four steps on the same screen.


## The review, by TigerBeetle's standards

**Verdict: do it, with changes.** Its main judgement is right: the pipeline stays whole. But move 1 is again chosen for room and carries two pieces of the pipeline out with it, and move 3 has no owner behind it. Exempt the file now, so that bytes stop choosing the boundaries.

### Changes, most important first
1. **Exempt `server.zig` by name now, not at the next wall.** The limit is a git check; for us it never decided a boundary. The design says past moves failed because they were chosen "by which feature needed room", then puts move 1 first because `pack` needs room. `pack`'s steps 0 and 1 touch only new files, so there is time to do it properly.
2. **Move 1: give the processes their own state; leave the slots behind.** Go straight to a `SidecarProcesses` struct holding `sidecar_channels`, `sidecar_kills` and `supervised`: a text commit, then the state commit directly after it, not "after `pack`". It returns decisions (pair or refuse, who ended, whose kill). About 18 KB belongs to it: the READY path, its checks and `SidecarChannel`. **Stay in the server:** `sidecar_on_close`'s slot loop (it switches on every `slot.stage`), `timeout_sidecar_response` (reads stages, calls Failures and Streams) and `all_sidecar_slots_stuck` (reads only slots, nothing of a process). The first two are stage edges, which its own section 3 says must not be cut. `cancel_slot` then stays private.
3. **Drop move 3.** "Queue, deadlines, accept, answers without a slot" is four subjects. `failure_respond` also answers for slots (`cancel_slot` calls it). The real part is the queue: the same linked list is written by hand twice (`suspended_*`, `mutation_waiting_*`). Use one queue type for both; your port of our `queue.zig` is there already, used only by IO.
4. **One end of the transaction before `pack` step 2.** The design puts the claim into two near copies. They have drifted already: a Zig mutation that writes nothing still gets a log entry, a sidecar's does not. Decide which is right, then make one function for revoke, claim, log entry and commit record, called by both.
5. **Repair the writers of pipeline state first, and all of them.** `commit_dispatch_completed` is set in 8 places (6 here, 2 in `server_stream_renders.zig`), not 5. The design misses the worse case: siblings write `slot.stage` itself (`server_mutations.zig:257, 273, 290`; `server_workers.zig:1103`). In `cancel_slot` the flag is set after the answer, not beside the reset, so folding it in is a change of order to argue, not a move.
6. **Fix the proofs** (below).

### The proofs
- **Text:** "each removed line appears among the added" misses reordering. Compare function by function, in order. `git diff --color-moved` is the cheap first look.
- **Seeded transcripts do not work as written.** `test-sidecar` logs at `.err`, the fuzz binary compiles the server's scope at `.err`, and neither has `--log-debug`. It needs a build that logs, and the lines with durations removed. The log's last checksum is the better proof: print it.
- **Wrong fuzzers for move 1.** Missing: `supervisor` and `worker_lifecycle`, which drive exactly this code.
- **The write ledger may change in a pure move:** it names functions after inlining. A difference is a question, not a failure.
- **Compiled code:** drop it as a gate; function sizes are a curiosity. Instruction counts and `compare` are enough.
- **Missing:** plant a few bugs in the moved code (wrong channel, kill not recorded, a cancel skipped) and see the fuzzers stop. For the state commit this matters more than any comparison. Also, private functions made `pub` leave `tidy`'s dead-code check.

### Order
Exemption, the sentence at the top, delete the experiment; writers of pipeline state; processes (text, then state); one transaction end; `pack` step 2; the queue type and the parts' checks; then a design for "who gets the next slot".

### The six rulings
1. **Cut or exempt:** exempt, today. Moves then happen only on merit.
2. **The close moves whole:** no. Processes say who ended; the server ends its slots. Our replica likewise keeps the message bus's callback.
3. **Admission stays:** yes, and so do the rest of move 3's functions.
4. **Budget in `tidy`:** no. We have none for files; it would recreate the wall every 8 KB. Our nearest precedent is the ratchet on function length, and its range is empty in both repositories. If you want a ratchet, use that: 12 functions here pass 70 lines, `commit_handle` at 162. (We are no model: I count 42 in `replica.zig`.)
5. **Processes as a part:** yes, now. Not for want of a fuzzer: one exists.
6. **Delete the experiment:** yes. Git remembers it.

### Claims checked
- **Right:** `replica.zig` is 565,736 bytes, 12,355 lines, exempted by name (line 1315, not 1316). `server.zig` is 261,302 bytes, 44% comments (`replica.zig`: 24%). The sibling call counts. `cancel_slot` and `pipeline_reset` reach every part.
- **Wrong: our parts are "each tested alone".** `client_sessions`, `client_replies` and `grid` have no test in their files and no fuzzer of their own; `journal` has one test. The whole-system simulator covers them. What they have is their own state.
- **Half wrong: nothing of ours takes the replica.** No file is only such functions, but `JournalType(Replica, Storage)` reaches its parent in 16 places and reads its op, checkpoint and message bus. Owning state is the test, not never seeing the parent.
- **Wrong: the rule that a kill reaches only the process meant is tested only by the simulation's harness.** `supervisor_fuzz.zig` was written for that question, with pids reused at once.
- **Wrong: 5 places finish a slot** (8), **and the transcripts can be had with `--log-debug`.**
- **Its reasons for keeping the pipeline whole** are ours: one place for control flow, one for state. A plainer one: a slot's stages are one state machine, and its checks are only readable beside its edges. Private helper types with their own `verify` can live in the same file, as our `PipelineQueue` does.

### No precedent
A file-size budget; files of functions over the whole server; several slots in flight through one dispatch (our commits are serial), so nothing of ours settles the "next free slot" question.

### Least sure of
- How cleanly the processes part separates: its shared-memory calls (`process_reaped`) must stay outside or be passed in. 36 lines of tests and fuzzers name `sidecar_channels`.
- Whether the log's difference on empty writes is deliberate; I found no decision that says so.
- The four "owed" flags. I think they are one real part, and the likeliest home of the next bug, but I read them rather than modelled them.
- Read only: I built and ran nothing.
