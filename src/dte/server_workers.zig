//! The server's workers and crons: a worker dispatched by a handle of
//! either runtime, from the checks that the server can take and record
//! it, through its run in a worker process of its own and the end of
//! that run, to the operation submitted for it and the entry that
//! resolves it; and the crons' runs. It owns what becomes of a dispatch
//! and of a cron's run; the slot either is given is the pipeline's
//! (`server.zig`). Functions that take the server (`Server.Workers`),
//! called by its tick, its poll and its commit paths.

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const project_shapes = @import("project.zig");
const cron = @import("cron.zig");
const failure_record = @import("failure_record.zig");
const failure_words = @import("failure_words.zig");
const fw_worker = @import("worker.zig");
const marks = @import("marks.zig");
const pd = @import("pending_dispatch.zig");
const server_file = @import("server.zig");
const protocol = @import("protocol.zig");
const wal_file = @import("wal.zig");
const json_check = @import("json_check.zig");
const runs_file = @import("runs.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

const CancelOutcome = server_file.CancelOutcome;
const SidecarChannel = @import("server_processes.zig").SidecarChannel;

pub fn ServerWorkersType(comptime App: type, comptime Server: type) type {
    return struct {
        const PipelineSlot = Server.PipelineSlot;
        const Wal = App.Wal;
        const WorkerDispatch = @FieldType(Server, "worker_dispatch");
        const HandleRender = @import("sidecar_dispatch.zig").HandleRenderType(App.body_max);
        const SidecarAnswer = @import("sidecar_answer.zig").SidecarAnswerType(App);
        /// Which crons and workers a server runs (`runs.zig`).
        pub const Runs = runs_file.RunsType(App.Operation);

        /// Tell the server which crons and workers it runs: once, before
        /// its sidecar is wired and before its first tick, by whoever
        /// starts it (main.zig, from the database's word and the start's
        /// `--run`; a test's harness). The crons it does not run are off
        /// in the schedule from here on. A server that was never told
        /// runs none (`Runs.State`), and is not wired (`recovered_end`).
        pub fn runs_set(server: *Server, runs: Runs) void {
            assert(!server.runs.given);
            assert(!server.sidecar_bus_wired);
            assert(server.tick_count == 0);
            assert(server.cron_schedule.running == null);
            runs.invariants();
            // Pair: the start names only crons and workers
            // (`start_runs.zig`), each once.
            for (runs.named, 0..) |named, value| {
                if (!named) continue;
                const operation: App.Operation = @enumFromInt(value);
                assert(operation.is_worker() or App.is_cron(operation));
            }
            server.runs = .{ .runs = runs, .given = true };
            for (App.crons, 0..) |operation, index| {
                if (!runs.has(operation)) server.cron_schedule.off(@intCast(index));
            }
            runs_check(server);
        }

        /// What holds of a server and what it runs, whatever it does:
        /// the schedule has exactly the crons it does not run off, no
        /// slot is a run of such a cron, and no worker slot holds a run
        /// of a worker it does not run. Reads every slot: paid for in
        /// tests (`Server.invariants`).
        pub fn runs_check(server: *const Server) void {
            const runs = &server.runs.runs;
            if (!server.runs.given) {
                // Never told: it runs nothing, and was never wired.
                assert(runs.trial);
                assert(!server.sidecar_bus_wired);
                return;
            }
            runs.invariants();
            for (App.crons, 0..) |operation, index| {
                assert(server.cron_schedule.runs(@intCast(index)) == runs.has(operation));
            }
            if (!runs.trial) return;
            if (comptime App.crons.len > 0) {
                for (server.pipeline_slots) |*slot| {
                    if (slot.kind != .cron) continue;
                    assert(runs.has(App.crons[slot.cron_index.?]));
                }
            }
            if (!server.sidecar_bus_wired) return;
            if (comptime !App.has_workers) return;
            for (&server.worker_dispatch.entries) |*entry| {
                if (entry.state == .free) continue;
                assert(runs.has(@enumFromInt(entry.worker)));
            }
        }

        /// The words of a worker that is not run, for a test's mark.
        pub const not_run_said = "not run, this database is a trial";

        /// End the dispatches whose worker this server does not run (a
        /// trial whose start did not name it): each `no_answer` with the
        /// truth as its reason (`runs.reason_not_run`), its end in the
        /// log (entry 5) as any run's, and a warning. Its failure action
        /// is submitted in the same poll (`submitted_start`) and
        /// resolves it, so a place is held for one action's time and
        /// nothing is kept to be sent later: a start that names the
        /// worker finds nothing waiting.
        ///
        /// No failure record: nothing failed, and a trial clicked through
        /// for a day would push the real failures out of the ring. The
        /// line has the reference.
        ///
        /// At every poll, and not once a tick as it was first: a place
        /// of the pending index was then held for up to a tick (10 ms)
        /// before its dispatch was ended, so a trial took at most 16
        /// actions that ask for a worker in 10 ms, and `kissly
        /// benchmark` saw `no_room` for 31 of 1,200 orders from four
        /// visitors and none after (2026-12-29). Bounded as before: one
        /// pass over the index, at most `PendingIndex` entries ended,
        /// each one write to the log, and an entry is ended once. A
        /// site pays one question at each poll (`runs.trial`). An
        /// application whose failure action asks for a worker again
        /// without end goes round once for each failure action that
        /// commits, with the requests taking their turns between
        /// (`submitted_held`).
        ///
        /// Nothing while the server waits to stop, its log is off or it
        /// takes no saves: the dispatch stays `pending`, is still never
        /// sent (`pending_next`), and the next start ends it
        /// (`recovered_end`).
        pub fn not_run_end(server: *Server) void {
            assert(server.sidecar_bus_wired);
            assert(server.runs.given);
            if (comptime !App.has_workers) return;
            const runs = &server.runs.runs;
            if (!runs.trial) return;
            if (server.stopping) return;
            if (log_off(server)) return;
            if (server.saves.refusal() != null) return;
            const index = server.pending_index;
            assert(index.len <= index.entries.len);
            // Bounded: one pass. Nothing here adds to the index or moves
            // an entry of it.
            for (index.entries[0..index.len]) |*dispatch| {
                if (dispatch.state != .pending) continue;
                const worker: App.Operation = @enumFromInt(dispatch.operation);
                assert(worker.is_worker());
                if (runs.has(worker)) continue;
                // One read from the log was ended at the start.
                assert(!dispatch.recovered);
                dispatch.end_not_run(runs_file.reason_not_run);
                dispatch.reference = Server.Failures.reference_take(server);
                run_ended_append(server, dispatch);
                server.runs.not_run[dispatch.operation] +|= 1;
                server.runs.not_run_total += 1;
                // Zero for no dispatch a server adds: its handle asked.
                assert(dispatch.asker != 0);
                const asker: App.Operation = @enumFromInt(dispatch.asker);
                log.mark.warn("ref={x:0>32}: worker .{s} (asked for by .{s}): " ++
                    not_run_said ++ ". Its failure action .{s} is told \"no_answer\"", .{
                    dispatch.reference,
                    @tagName(worker),
                    @tagName(asker),
                    @tagName(App.worker_failure(worker)),
                });
            }
        }

        /// Room for `not_run_report`'s list: every worker's name, a count
        /// of at most ten digits, and what stands between two.
        const not_run_list_max = size: {
            @setEvalBranchQuota(project_shapes.branches_max);
            var size: usize = 0;
            for (Runs.operations) |operation| {
                if (!operation.is_worker()) continue;
                size += @tagName(operation).len + " ".len + 10 + ", ".len;
            }
            break :size size;
        };

        /// At a metrics interval in which more workers were not run: how
        /// many since the start, by worker. Silent while the count does
        /// not move: a trial nobody acts on says it at its start only.
        pub fn not_run_report(server: *Server) void {
            if (comptime !App.has_workers) return;
            const state = &server.runs;
            assert(state.not_run_said <= state.not_run_total);
            if (state.not_run_said == state.not_run_total) return;
            assert(state.runs.trial);
            state.not_run_said = state.not_run_total;
            var list_buffer: [not_run_list_max]u8 = undefined;
            var list = std.io.fixedBufferStream(&list_buffer);
            for (state.not_run, 0..) |count, value| {
                if (count == 0) continue;
                const worker: App.Operation = @enumFromInt(value);
                assert(worker.is_worker());
                assert(!state.runs.has(worker));
                if (list.pos > 0) list.writer().writeAll(", ") catch unreachable;
                list.writer().print("{s} {d}", .{ @tagName(worker), count }) catch unreachable;
            }
            assert(list.pos > 0);
            log.mark.warn("{d} workers not run since the start, this database is a trial: " ++
                "{s}. The failure action of each was told \"no_answer\". To run one, name " ++
                "it at the start: --run=<names>", .{
                state.not_run_total,
                list.getWritten(),
            });
        }

        /// Null when what a native handle dispatched can be committed;
        /// otherwise what its client is told, with a warning. The calls
        /// were within the limits, the operation is one that writes
        /// (else the request failed: the handler has to change), the
        /// server has a working log to record them in (else nothing was
        /// applied, and asking again will not help until the server is
        /// restarted: `dispatches_have_log`), and each worker it asks for
        /// has a place (else nothing was applied, and asking again can
        /// work).
        /// Pair: a sidecar's handle is held to the same four, with the
        /// same answers: the first where its `worker` call throws, the
        /// others when its RESULT is parsed (`dispatches_have_log`,
        /// `dispatches_have_room`).
        pub fn native_dispatches_refused(
            server: *Server,
            reference: u128,
            operation: App.Operation,
            dispatches: *const fw_worker.DispatchScope,
        ) ?CancelOutcome {
            assert(dispatches.count <= constants.dispatches_per_handle_max);
            if (dispatches.refused) |refusal| {
                assert(dispatches.refused_name.len > 0);
                switch (refusal) {
                    .too_many => log.mark.warn("ref={x:0>32}: handle refused: .{s}: " ++
                        "worker.{s}: a handle dispatches at most {d} workers", .{
                        reference,
                        @tagName(operation),
                        dispatches.refused_name,
                        constants.dispatches_per_handle_max,
                    }),
                    .body_too_large => log.mark.warn("ref={x:0>32}: handle refused: .{s}: " ++
                        "worker.{s}: the body is more than {d} bytes of JSON", .{
                        reference,
                        @tagName(operation),
                        dispatches.refused_name,
                        fw_worker.body_max,
                    }),
                }
                return .failed;
            }
            if (dispatches.count == 0) return null;
            if (!operation.is_mutation()) {
                // The build marks a handle that dispatches as one that
                // writes; this one it did not see dispatch.
                log.mark.warn("ref={x:0>32}: handle refused: .{s} dispatches {d} workers " ++
                    "and is not marked as a mutation", .{
                    reference,
                    @tagName(operation),
                    dispatches.count,
                });
                return .failed;
            }
            if (!dispatches_have_log(server, reference, operation, dispatches.count)) {
                return .no_log;
            }
            // A Zig handle resolves no dispatch: a submitted operation
            // is a sidecar's (`submitted_send`).
            const refusal = place_refusal(server, dispatches.bytes(), dispatches.count) orelse
                return null;
            log.mark.warn("ref={x:0>32}: handle refused: no room: .{s} dispatches {s}", .{
                reference,
                @tagName(operation),
                place_refusal_say(server, refusal),
            });
            return .no_room;
        }

        /// Whether every worker this slot's handler asked for has a place
        /// for it (with a warning that names the first that has none). A
        /// dispatch is logged with the request's writes, so one that
        /// has no place must be refused here: logged and then
        /// dropped, it would be lost until the next start and come back
        /// then. Nothing adds to the index between this check and the
        /// commit: adding is a mutation's, and this slot has the turn.
        ///
        /// An operation submitted for a dispatch is never refused: it
        /// resolves that dispatch in the transaction that records its
        /// own, at most one (`submitted_dispatches_max`, a violation
        /// when its answer was parsed), so its own, of whichever worker,
        /// takes the place the resolved one gives up, in the order the
        /// commit and recovery apply the entry
        /// (`PendingDispatch.place`): a chain counts against the worker
        /// first asked for. The liveness of the workers rests on it:
        /// were it refused, its dispatch would wait for a place only
        /// another dispatch's end can free, and every unresolved
        /// dispatch could come to wait so, none ever resolving.
        pub fn dispatches_have_room(server: *Server, slot: *const PipelineSlot) bool {
            assert(slot.stage == .handle_pending);
            const count = slot.sidecar.handle_dispatch_count;
            assert(count <= constants.dispatches_per_handle_max);
            if (count == 0) return true;
            assert(slot.sidecar.is_mutation);
            if (slot.sidecar.worker_completes_op != 0) {
                submitted_room_check(server, slot, count);
                return true;
            }
            const refusal = place_refusal(server, slot.sidecar.handle_dispatches(), count) orelse
                return true;
            // The request's own line says it to the developer (`slot_failed`).
            log.mark.debug("ref={x:0>32}: sidecar: handle RESULT refused: .{s} dispatches {s}", .{
                slot.reference,
                @tagName(slot.sidecar.operation),
                place_refusal_say(server, refusal),
            });
            return false;
        }

        /// The room of a submitted operation's dispatches: the place of
        /// the dispatch it resolves, which the index holds, ended and
        /// served by this slot alone (I4). The index does not grow.
        fn submitted_room_check(server: *const Server, slot: *const PipelineSlot, count: u8) void {
            assert(slot.kind == .submitted);
            assert(count >= 1);
            // Pair: an answer with more was refused when it was parsed
            // (`parse_dispatches_section_into_slot`).
            assert(count <= constants.submitted_dispatches_max);
            const index = server.pending_index;
            const resolved = index.find(.{
                .op = slot.sidecar.worker_completes_op,
                .index = slot.sidecar.worker_completes_index,
            }).?;
            assert(resolved.state == .ended);
            assert(resolved.in_slot);
            assert(!resolved.held);
            assert(index.len >= 1);
            assert(index.len - 1 + count <= index.len);
            assert(index.len <= index.entries.len);
        }

        /// Whether the server can record the `count` workers a handle
        /// of either runtime dispatched (with a warning when it
        /// cannot). What it protects: a dispatch is recorded only in
        /// the log entry of its handle (`wal.zig`), and the client is
        /// told the request succeeded. With no log (a server started
        /// without one: test servers), or one turned off after a write
        /// to it failed (`Wal.disabled`, kept running by the owner's
        /// decision: `decision-wal-dispatch-crash.md`), the dispatch
        /// would be queued in memory only, and lost with no record if
        /// the server stopped before the operation submitted for it
        /// committed. What it
        /// gets instead: the operation is refused whole, before any of
        /// it is applied: a request's client is told nothing changed
        /// and that asking again will not help (`.no_log`): it will
        /// not, until the server is restarted with a log it can write.
        /// Who checks: `parse_combined_result_into_slot` for a
        /// sidecar's answer (a request's, a submitted operation's, a
        /// cron's), `native_dispatches_refused` for a Zig handle's.
        /// A handle that dispatches nothing is not held to it: its
        /// writes are in the database, which is the record of them.
        /// The one entry whose own write fails is rolled back with its
        /// transaction (`Wal.commit_prepared`, `.log_off`), so no
        /// dispatch is ever in memory only.
        pub fn dispatches_have_log(
            server: *const Server,
            reference: u128,
            operation: App.Operation,
            count: u8,
        ) bool {
            assert(reference != 0);
            assert(count <= constants.dispatches_per_handle_max);
            if (count == 0) return true;
            assert(operation.is_mutation());
            if (server.wal) |wal| {
                if (!wal.disabled) return true;
            }
            log.mark.warn("ref={x:0>32}: handle refused: no log: .{s} dispatches {d} " ++
                "workers, and the server {s}: the dispatch would not be recorded. " ++
                "Nothing applied", .{
                reference,
                @tagName(operation),
                count,
                if (server.wal == null)
                    "has no log"
                else
                    "has turned its log off after a write to it failed (restart it)",
            });
            return false;
        }

        /// A worker that a handle asked for and that has no place for it.
        const PlaceRefusal = struct {
            worker: App.Operation,
            /// How many of it the handle asked for.
            asked: u8,
            placed: Wal.PendingIndex.Placed,
        };

        /// Null when each worker that a handle asked for has a place for
        /// it; otherwise the first that has none. The handle resolves no
        /// dispatch: a request's or a cron's, of either runtime. The one
        /// way the index grows (an operation submitted for a dispatch
        /// takes the place it resolves: `dispatches_have_room`).
        ///
        /// Each worker has `constants.worker_places_max` places, counted
        /// by `PendingDispatch.place`: a chain that began with another
        /// worker holds that one's. Held dispatches have entries of
        /// their own, up to `constants.held_max` of a worker; those past
        /// it count (`PendingIndex.Placed.counted`), so that no worker
        /// has more than its `worker_dispatches_max` entries. Held ones
        /// released (`held_release`) can take its count past its places:
        /// a handle that asks for it is then refused until enough
        /// resolve, which nothing stops.
        ///
        /// The one time a worker has more entries than that: a deploy
        /// that takes a worker away or gives it another name. What it
        /// asked for is gone with it (recovery skips it), and a chain in
        /// its place is read back in the place of the worker it had come
        /// to. So the index's own size is checked too, whatever each
        /// worker's count.
        fn place_refusal(server: *const Server, dispatches: []const u8, count: u8) ?PlaceRefusal {
            assert(count > 0);
            assert(count <= constants.dispatches_per_handle_max);
            const index = server.pending_index;
            var asked: [constants.dispatches_per_handle_max]PlaceRefusal = undefined;
            var workers: u8 = 0;
            var pos: usize = 0;
            for (0..count) |_| {
                // Pair: parsed, and its worker checked, where it entered
                // (`add_dispatches_to_pending` says where).
                const parsed = pd.parse_one_dispatch(dispatches, &pos).?;
                const worker = pd.worker_operation(App.Operation, parsed.name).?;
                for (asked[0..workers]) |*other| {
                    if (other.worker != worker) continue;
                    other.asked += 1;
                    break;
                } else {
                    asked[workers] = .{
                        .worker = worker,
                        .asked = 1,
                        .placed = index.placed(@intFromEnum(worker)),
                    };
                    workers += 1;
                }
            }
            assert(pos == dispatches.len);
            assert(workers >= 1);
            for (asked[0..workers]) |refusal| {
                const counted = refusal.placed.counted() + refusal.asked;
                if (counted > constants.worker_places_max) return refusal;
            }
            if (index.len + count > index.entries.len) return asked[0];
            return null;
        }

        /// The words of a refusal for room, for the log line, the
        /// failure's record, its page in development and a test's step:
        /// which worker, and what to do. In `Server.failure_text_buf`,
        /// for the slot's failure, read next (`Failures.no_room`).
        fn place_refusal_say(server: *Server, refusal: PlaceRefusal) []const u8 {
            assert(refusal.asked >= 1);
            const placed = refusal.placed;
            const name = @tagName(refusal.worker);
            var held_buf: [place_held_words.len + 5]u8 = undefined;
            const held = if (placed.held == 0) "" else std.fmt.bufPrint(
                &held_buf,
                place_held_words,
                .{placed.held},
            ) catch unreachable; // A u16 has 5 digits at most.
            const text = std.fmt.bufPrint(&server.failure_text_buf, place_refusal_words, .{
                name,
                refusal.asked,
                constants.worker_places_max,
                placed.in_flight,
                held,
            }) catch unreachable; // The comptime block below.
            assert(text.len > 0);
            server.no_room_text_len = @intCast(text.len);
            return text;
        }

        const place_held_words = ", and {d} are held (their failure action did not commit)";
        const place_refusal_words = "worker.{s}, {d} more, and its {d} places are taken: {d} " ++
            "wait, run or are being recorded{s}. A place is free when one " ++
            "of them has ended. If they are slow to end, what the worker calls is slow or " ++
            "silent: give it a shorter `// timeout`, or have the handle refuse before it asks";

        comptime {
            @setEvalBranchQuota(project_shapes.branches_max);
            var longest: usize = 0;
            for (std.meta.fieldNames(App.Operation)) |name| longest = @max(longest, name.len);
            // A name, the words of those held, and four numbers of at
            // most five digits.
            assert(place_refusal_words.len + longest + place_held_words.len + 5 * 5 <=
                protocol.failure_text_max);
        }

        /// Add the dispatches of the entry just committed (`wal_op`) to
        /// the pending index. For a handle of either runtime:
        /// `dispatches` is the section the entry holds.
        /// `dispatched_at` is the dispatching operation's time, in
        /// seconds: what its log entry is stamped with, and what
        /// recovery gives the dispatch when it reads the entry back.
        /// `place`: the one the dispatching operation gave up, when it was
        /// submitted for a dispatch; null, and each is in its own
        /// worker's. `asker`: the dispatching operation.
        pub fn add_dispatches_to_pending(
            server: *Server,
            dispatches: []const u8,
            count: u8,
            wal_op: u64,
            dispatched_at: i64,
            place: ?protocol.OperationValue,
            asker: App.Operation,
        ) void {
            assert(wal_op > 0);
            assert(!asker.is_worker());
            assert(dispatched_at > 0);
            assert(count > 0);
            assert(count <= constants.dispatches_per_handle_max);
            var dpos: usize = 0;
            for (0..count) |index| {
                // Pair: a sidecar's dispatches were parsed and their
                // names checked when the RESULT arrived
                // (`parse_dispatches_section_into_slot`); a native
                // handle's were written by `worker.zig`, whose names
                // are the worker operations.
                const parsed = pd.parse_one_dispatch(dispatches, &dpos).?;
                // A dispatch's target is a worker: the run time's half
                // of a pair whose other half is the build's
                // (`worker_uses_check`, `annotation_body_checks.zig`:
                // `worker.<name>(` in a `[handle]` is the one way to
                // dispatch). What the scanner cannot see (a module
                // outside the scanned directory, a name built at run
                // time) was refused with its request, `.failed` as a
                // case the build rules out would be
                // (`parse_dispatches_section_into_slot`), and never
                // reaches the log or this index.
                assert(pd.worker_operation(App.Operation, parsed.name) != null);
                // The same identity recovery gives it: this entry's op
                // and the dispatch's place in it.
                const id: pd.DispatchId = .{ .op = wal_op, .index = @intCast(index) };
                var dispatch = pd.PendingDispatch.init(
                    App.Operation,
                    id,
                    parsed,
                    dispatched_at,
                    place,
                ).?;
                dispatch.asker = @intFromEnum(asker);
                // There is room (`dispatches_have_room`), and no other
                // dispatch has this identity: every entry has a place
                // of its own in the log.
                const added = server.pending_index.add(dispatch);
                assert(added);
            }
            assert(dpos == dispatches.len);
            // Pair: an entry that dispatches and could not be written
            // was rolled back (`Wal.commit_prepared`, `.log_off`).
            assert(!server.wal.?.disabled);
            assert(wal_op < server.wal.?.op);
        }

        /// The log takes no writes (`Wal.disabled`): nothing
        /// worker-related happens until the restart. No run is started,
        /// and nothing is submitted for a run that ended
        /// (`dispatch_pending_workers`, `submitted_start`), so that
        /// nothing worker-related commits without its log entry: every
        /// unresolved dispatch waits for the next start, which records
        /// each once. The cost is delay, never a second record.
        fn log_off(server: *const Server) bool {
            const wal = server.wal orelse return false;
            return wal.disabled;
        }

        /// While the log takes no writes, say so at every metrics
        /// interval, with what it has cost so far. A server in this
        /// state looks healthy from outside; its log line is the only
        /// place it shows.
        pub fn log_off_report(server: *const Server) void {
            const wal = server.wal orelse return;
            if (!wal.disabled) return;
            log.mark.warn("running without the log since op {d}: {d} entries not written. " ++
                "Worker work waits for a restart: {d} worker dispatches unresolved, none " ++
                "run or submitted until then; a request whose handler dispatches a worker " ++
                "is refused", .{
                wal.op_unwritten_first,
                wal.entries_unwritten,
                server.pending_index.len,
            });
        }

        /// At every metrics interval, the dispatches held: work that
        /// is stopped, which no request's answer shows.
        pub fn held_report(server: *const Server) void {
            const held = server.pending_index.held_count();
            if (held == 0) return;
            log.mark.warn("{d} worker dispatches held (their failure actions were " ++
                "refused: deploy a fix, or restart the server, and they are sent again)", .{
                held,
            });
        }

        /// At start, once the log is recovered: every dispatch it left
        /// unresolved ended with the server that ran it, and is never
        /// run again (a worker runs at most once per dispatch, I2). One
        /// whose end the log holds (entry 5) keeps it, and what it came
        /// to is submitted: the operation it named, with its id and
        /// data, or its failure operation. One with no end there cannot
        /// be known to have finished or not: it ends `no_answer`, with
        /// a failure record (cause `worker_server_restarted`) and its
        /// entry 5, and its failure operation is submitted
        /// (`submitted_start`). Called once, when the sidecar is wired
        /// and the tables are the project's: by a start after its
        /// migrations (main.zig: the entries it appends are the new
        /// tables', and a start that fails before them appends none,
        /// `docs/internal/decision-start-order.md`), by a test in
        /// `wire_sidecar_test`. The failure record is set by then, and
        /// nothing is dispatched before: a server that takes callers has
        /// not ticked, and one that has ticked only paired its processes
        /// (`Processes.start_tick`).
        pub fn recovered_end(server: *Server) void {
            const restarted_reason = "the server stopped before the worker's run ended: " ++
                "whether it ran is not known";
            assert(server.sidecar_bus_wired);
            // Pair: whoever wires a server has told it what it runs.
            assert(server.runs.given);
            if (server.accepting) assert(server.tick_count == 0);
            const index = server.pending_index;
            assert(index.len <= index.entries.len);
            if (index.len == 0) return;
            // The records are stamped with the time, which the first
            // tick has not read yet.
            server.update_time();
            assert(server.state_machine.now_ms > 0);
            for (index.entries[0..index.len]) |*dispatch| {
                // Pair: recovery adds every dispatch it reads as
                // `pending`, and ends one an entry 5 names
                // (`wal.recover_dispatches`); nothing has run since.
                assert(dispatch.state != .running);
                assert(!dispatch.recovered);
                assert(!dispatch.in_slot);
                assert(!dispatch.held);
                assert(dispatch.lost == 0);
                dispatch.recovered = true;
                const worker: App.Operation = @enumFromInt(dispatch.operation);
                assert(worker.is_worker());
                if (dispatch.state == .ended) {
                    assert(dispatch.reference != 0);
                    log.mark.info("ref={x:0>32}: worker .{s} (dispatch op={d} index={d}): " ++
                        "unfinished in the log at start, its run ended ({s}): what it " ++
                        "came to is submitted", .{
                        dispatch.reference,
                        @tagName(worker),
                        dispatch.id.op,
                        dispatch.id.index,
                        @tagName(dispatch.end),
                    });
                    continue;
                }
                assert(dispatch.reference == 0);
                dispatch.end_set(.{ .failed = .{ .ended = .no_answer } }, restarted_reason);
                dispatch.reference = Server.Failures.reference_take(server);
                run_ended_append(server, dispatch);
                Server.Failures.worker_run_failed(server, .{
                    .reference = dispatch.reference,
                    .operation = worker,
                    .dispatch_op = dispatch.id.op,
                    .dispatch_index = dispatch.id.index,
                    .attempt = 1,
                    // No run of this server's: nothing was timed.
                    .call_ticks = 0,
                }, .worker_server_restarted, "");
                log.mark.warn("ref={x:0>32}: worker .{s} (dispatch op={d} index={d}): " ++
                    "unfinished in the log at start. Whether it ran is not known, so it " ++
                    "is not run: its failure action .{s} is submitted", .{
                    dispatch.reference,
                    @tagName(worker),
                    dispatch.id.op,
                    dispatch.id.index,
                    @tagName(App.worker_failure(worker)),
                });
            }
        }

        /// The worker process `process` is gone: its connection closed,
        /// and its kill was asked, by the server as it ended the
        /// connection (`terminate_sidecar_connection`) or at the close,
        /// whoever made it (`sidecar_process_closed`: a worker process is
        /// paired only with a pid to kill, `sidecar_ready_refused`). Its
        /// entry is held until its reap (`WorkerDispatch.end_lost`, rule
        /// H's gone), or freed now if it had finished with its slot
        /// (`done = g`) or was reaped already: no slot is given to
        /// another run while its process may still store into it. A run
        /// that was out to it and had finished (`done = g`, the close
        /// read before the poll that would have seen it) is taken as the
        /// poll takes it: its RESULT stands whole (`lost_answer_take`),
        /// and it ends as it answered. One that had not ends `no_answer`
        /// (cause `worker_process_ended`), and is never run again: it
        /// may have done some or all of its work. A run being stopped
        /// (`stopping`) was ended by the server already: its entry is
        /// only freed. There is no entry of a run that answered, was
        /// cut short, or settled: each is taken in the poll that read it
        /// (`runs_take`), and a close comes between polls.
        pub fn workers_of_ended_process(server: *Server, process: u64) void {
            assert(server.sidecar_bus_wired);
            assert(process != 0);
            // One run per process (I7): the loop runs at most once.
            var ended: u8 = 0;
            while (server.worker_dispatch.entry_of(process)) |entry| {
                assert(ended == 0);
                ended += 1;
                assert(entry.owner == process);
                switch (entry.state) {
                    .in_flight => {
                        if (server.worker_dispatch.lost_answer_take(entry, server.tick_count)) {
                            // Its process is gone already: nothing to
                            // replace if the run failed.
                            _ = run_answered(server, entry);
                            server.worker_dispatch.release(entry);
                            continue;
                        }
                        run_end(
                            server,
                            entry.dispatch_id(),
                            .{ .failed = .{ .ended = .no_answer } },
                            "",
                            .worker_process_ended,
                            "",
                            // Cut off now, as the server learns its process ended.
                            server.tick_count -% entry.dispatched_tick,
                        );
                    },
                    .stopping => {},
                    .free, .completed, .gone => unreachable,
                }
                server.worker_dispatch.end_lost(entry);
            }
            assert(server.worker_dispatch.entry_of(process) == null);
        }

        /// The worker processes a run can be given to, how many and the
        /// first: ready, and holding no
        /// entry (`WorkerDispatch.idle`): no run is out to it, none of
        /// its answers waits, and none of its runs is being stopped. A
        /// process runs one run at a time (I7), so that stopping a run
        /// (killing its process) stops that run and nothing else.
        pub fn worker_channels_idle(server: *const Server) WorkerChannelsIdle {
            var idle: WorkerChannelsIdle = .{ .count = 0, .first = null };
            for (&server.processes.channels) |*channel| {
                if (!channel.ready) continue;
                if (channel.role != .worker) continue;
                assert(channel.process != 0);
                // Reaped, its close not yet read: it runs nothing, and a
                // run given it would wait for that close to end it.
                if (channel.reaped) continue;
                if (!server.worker_dispatch.idle(channel.process)) continue;
                // Its last run failed, and the IO has not passed since:
                // it may have said it is leaving (`run_failed_hold`).
                if (channel.run_failed_pass) |pass| {
                    assert(pass <= server.io.passes);
                    if (pass == server.io.passes) continue;
                }
                if (idle.first == null) idle.first = channel;
                idle.count += 1;
            }
            assert(idle.count <= constants.worker_processes_max);
            return idle;
        }

        const WorkerChannelsIdle = struct { count: u8, first: ?*const SidecarChannel };

        /// Give `pending` dispatches to idle worker processes, each in a
        /// free worker slot, in the order of the pending index. That is
        /// not the order they were dispatched in: the index fills a
        /// resolved dispatch's place with its last entry
        /// (`PendingIndex.resolve`). Each is sent within the poll that
        /// finds a process and a slot for it, so the order decides only
        /// which of several waiting goes first when processes are
        /// short. Stops when no process is idle or no slot is free, or
        /// every worker waited for has to leave the idle ones to others
        /// (`run_has_room`): the dispatch waits, pending, and its timeout
        /// counts from when it is sent.
        ///
        /// None is sent while a kill waits to be taken
        /// (`Server.sidecar_kill_waits`). A slot whose process went
        /// before it finished with it is held until its reap
        /// (`workers_of_ended_process`), so that none of the old run
        /// reads or writes what the next is given (I7, I8). Whoever runs
        /// the server takes every kill before it calls it again
        /// (main.zig).
        pub fn dispatch_pending_workers(server: *Server) void {
            // Reachability: gated by `sidecar_bus_wired` in tick.
            assert(server.sidecar_bus_wired);
            // A server that waits to stop begins nothing (`stop_wait.zig`).
            if (server.stopping) return;
            if (server.sidecar_kill_waits()) return;
            // A run's end could not be recorded (`log_off`).
            if (log_off(server)) return;
            // What it came to could not be saved (`server_saves.zig`): it
            // is not begun, and waits as it does for a process.
            if (server.saves.refusal() != null) return;
            const index = server.pending_index;
            assert(index.len <= index.entries.len);
            // Nearly always so, and asked at every poll: nothing waits,
            // and no process is counted.
            if (index.len == 0) return;
            // Bounded: each pass starts one run, and the last finds no
            // dispatch that may run or no process idle.
            for (0..index.entries.len + 1) |_| {
                // First, for its cost: with every process in a run, no
                // tick reads the index, which holds as many dispatches
                // as the project's workers have places.
                const idle = worker_channels_idle(server);
                const channel = idle.first orelse return;
                const dispatch = pending_next(server, idle.count) orelse return;
                assert(dispatch.state == .pending);
                // A worker's function is started at most once per
                // dispatch (I2): nothing sets `running` back to
                // `pending`, and a dispatch read from the log at start
                // was ended there (`recovered_end`).
                assert(!dispatch.recovered);
                assert(dispatch.reference == 0);
                assert(dispatch.id.valid());

                const slot = server.worker_dispatch.acquire_slot() orelse return; // backpressure
                const worker: App.Operation = @enumFromInt(dispatch.operation);
                assert(worker.is_worker());
                // A trial never sends the CALL of a worker its start did
                // not name: `pending_next` offers none, `not_run_end`
                // ends them.
                assert(server.runs.given);
                assert(server.runs.runs.has(worker));
                const name = dispatch.name_slice();
                if (constants.verify) assert(std.mem.eql(u8, @tagName(worker), name));
                server.worker_dispatch.dispatch(
                    slot,
                    // The program's own word: the entry keeps the
                    // pointer, and outlives its place in the index.
                    @tagName(worker),
                    dispatch.args_slice(),
                    dispatch.id,
                    channel.process,
                    server.tick_count,
                    App.worker_timeout_ticks(worker),
                );
                dispatch.state = .running;
                // The run's own reference: a run is not a slot's. The
                // dispatch keeps it for the records of what follows.
                const entry = &server.worker_dispatch.entries[slot];
                assert(entry.reference == 0);
                entry.reference = Server.Failures.reference_take(server);
                entry.worker = dispatch.operation;
                dispatch.reference = entry.reference;
                assert(!server.worker_dispatch.idle(channel.process));
            } else unreachable;
        }

        /// Whether `worker` may run in one more process, `free` of them
        /// idle: the more it runs in, the more it has to leave
        /// (`constants.worker_run_may`). A run counts for as long as it
        /// keeps a process from the others: one told to stop until its
        /// process has finished or is reaped too
        /// (`WorkerDispatch.runs_of`). By the worker that runs, and not
        /// the place it holds: the process waits for its service. A
        /// process that died is not free until another is started in its
        /// place: until then the workers with runs may have fewer.
        pub fn run_has_room(server: *const Server, worker: App.Operation, free: u8) bool {
            assert(worker.is_worker());
            const runs = server.worker_dispatch.runs_of(@intFromEnum(worker));
            return constants.worker_run_may(runs, free);
        }

        /// The oldest dispatch whose run has not started (its id:
        /// `DispatchId.older`) and whose worker may run in one more
        /// of the `free` processes (`run_has_room`), or null. Not the index's order, which a
        /// resolve changes (`PendingIndex.resolve` moves the last entry
        /// into the place freed): in that order, a chain of workers,
        /// each dispatched into the place its predecessor's resolve
        /// gave up, took the front of the index again and again, and a
        /// dispatch behind it never ran while worker processes were
        /// fewer than the chains. Oldest first, as the operations of
        /// ended runs are submitted (`submitted_next`).
        fn pending_next(server: *Server, free: u8) ?*pd.PendingDispatch {
            const index = server.pending_index;
            var oldest: ?*pd.PendingDispatch = null;
            for (index.entries[0..index.len]) |*dispatch| {
                if (dispatch.state != .pending) continue;
                // Not run by this server: never sent, and ended by the
                // tick (`not_run_end`).
                if (!server.runs.runs.has(@enumFromInt(dispatch.operation))) continue;
                if (oldest) |other| {
                    if (!dispatch.id.older(other.id)) continue;
                }
                if (!run_has_room(server, @enumFromInt(dispatch.operation), free)) continue;
                oldest = dispatch;
            }
            return oldest;
        }

        /// Take what the worker slots hold for the server since
        /// `poll_completions`: the runs that answered, the runs it cut
        /// short, and the stopped runs whose processes have finished
        /// with their slots. Called after `poll_completions`, in the same poll,
        /// so that none of these is left at a close
        /// (`WorkerDispatch.entry_of`), and the entry of a process that
        /// answered is free by the next dispatch.
        pub fn runs_take(server: *Server) void {
            assert(server.sidecar_bus_wired);
            runs_answered_take(server);
            runs_cut_short_take(server);
            stops_settled_take(server);
        }

        /// The runs that answered (`completed` transport entries): each
        /// one's end goes into its pending dispatch, its failure, if it
        /// failed, into the record, and its entry is released. A run
        /// that failed, of any class (`protocol.FailureClass`: it threw,
        /// an assertion, a limit, a CALL it could not read), costs its
        /// process nothing: the process takes its next run (the
        /// adapters' contract, 2.7), once the IO has passed again
        /// (`run_failed_hold`). Only a process whose answer broke
        /// the protocol (`answer_violation`) is replaced before it runs
        /// again (`Server.Processes.worker_process_replace`): its SDK
        /// cannot vouch for itself.
        fn runs_answered_take(server: *Server) void {
            // Bounded: each pass releases one entry.
            while (server.worker_dispatch.take_completed()) |entry| {
                const violated = run_answered(server, entry);
                const process = entry.owner;
                const failed = entry.run_failure == .failed;
                server.worker_dispatch.release(entry);
                if (failed) run_failed_hold(server, process);
                if (violated) Server.Processes.worker_process_replace(server, process);
            }
        }

        /// The process whose run failed is given no run until the IO has
        /// passed once more. An adapter whose process exits after a
        /// failed run (the Zig adapter: a read of the run's failed, and
        /// no code of the worker may run after it) shuts its socket down
        /// and then stores the failure (`sidecar_leave`, then
        /// `sidecar_finish`). Without this the look that takes the
        /// failure could give the process the run that waits, and that
        /// run would end `no_answer` with the process, never started and
        /// never run again (I2). The close came before the failure was
        /// stored, so the kernel has it by now, and one pass of the IO
        /// reads it (io_uring: the shutdown queued the receive's
        /// completion on this thread, and every pass enters the kernel;
        /// `io.zig`, "a peer's shutdown is read in the next pass"): the
        /// channel is reset at that close, before any run is given.
        ///
        /// A process that stays (TypeScript's, Rust's) is idle again
        /// after that pass: at most a tick later, and only after a run
        /// that failed.
        ///
        /// What remains: the server reads the close between the
        /// process's shutdown and its store. The run, which had failed,
        /// is then said as one whose process ended, without its text
        /// (`workers_of_ended_process`). No other run is touched.
        fn run_failed_hold(server: *Server, process: u64) void {
            assert(process != 0);
            assert(server.worker_dispatch.idle(process));
            // Pair: a close resets the channel, and comes between
            // looks, while this run was taken in the look that read it
            // (`worker_process_replace`). A run whose close was read
            // first is taken there (`workers_of_ended_process`).
            const index = server.processes.channel_of_process(process).?;
            const channel = &server.processes.channels[index];
            assert(channel.role == .worker);
            channel.run_failed_pass = server.io.passes;
        }

        /// A run that answered (`completed`): its end into its pending
        /// dispatch, its failure, if it failed, into the record. Whether
        /// its answer broke the protocol (`answer_violation`). The entry
        /// is the caller's to release.
        fn run_answered(server: *Server, entry: *const WorkerDispatch.Entry) bool {
            assert(entry.state == .completed);
            const id = entry.dispatch_id();
            // Pair: a run is sent from its pending dispatch, which
            // stays until an entry resolves it.
            const dispatch = server.pending_index.find(id).?;
            assert(dispatch.state == .running);
            assert(dispatch.reference == entry.reference);
            const call_ticks = entry.answered_tick -% entry.dispatched_tick;
            switch (entry.run_failure) {
                .none => switch (entry.result_kind) {
                    .none => run_end(server, id, .none, "", null, "", call_ticks),
                    .named => named_take(server, entry, call_ticks),
                    .failed => unreachable,
                },
                .failed => {
                    assert(entry.result_kind == .failed);
                    const text = entry.result_data_slice();
                    // Its class is the record's, by its cause; the
                    // failure operation is told `threw` whatever the
                    // class (piece 10.2: the log's format is unchanged).
                    run_end(
                        server,
                        id,
                        .{ .failed = .{ .ended = .threw } },
                        "",
                        failure_record.Cause.of_class(entry.result_class.?, true),
                        text,
                        call_ticks,
                    );
                },
                // Not an answer: cut short (`runs_cut_short_take`).
                .queries_too_many, .query_malformed => unreachable,
                .answer_malformed => run_end(
                    server,
                    id,
                    .{ .failed = .{ .ended = .threw } },
                    "",
                    .answer_violation,
                    "",
                    call_ticks,
                ),
            }
            // Ended, and in the index until what it submits resolves
            // it (`submitted_start`, later in this poll).
            const dispatch_ended = server.pending_index.find(id).?;
            assert(dispatch_ended.state == .ended);
            return entry.run_failure == .answer_malformed or
                (entry.run_failure == .none and dispatch_ended.end == .failed);
        }

        /// The runs cut short (a query past the most, or a turn handed
        /// over with no QUERY of the run): ended as a run past its
        /// deadline is, on the server's word and not its process's
        /// (`run_stop`). Its process, still in the function, is not
        /// idle until it finishes, closes or is killed (I7, I8).
        fn runs_cut_short_take(server: *Server) void {
            // Bounded: each pass moves one entry out of `in_flight`.
            while (server.worker_dispatch.take_cut_short()) |entry| {
                assert(entry.state == .in_flight);
                assert(entry.cut_short());
                const cause: failure_record.Cause = switch (entry.run_failure) {
                    .queries_too_many => .worker_queries_too_many,
                    .query_malformed => .answer_violation,
                    .none, .failed, .answer_malformed => unreachable,
                };
                run_stop(
                    server,
                    entry,
                    .threw,
                    cause,
                    "",
                    entry.answered_tick -% entry.dispatched_tick,
                );
            }
        }

        /// The stopped runs whose processes have finished with their
        /// slots (`done = g`, `WorkerDispatch.Entry.settled`): the entry
        /// is released, and the process replaced before it runs again: a
        /// run the server ended may have left timers and promises behind
        /// it that would reach into the next.
        fn stops_settled_take(server: *Server) void {
            // Bounded: each pass releases one entry.
            while (server.worker_dispatch.take_settled()) |entry| {
                assert(entry.state == .stopping);
                const process = entry.owner;
                server.worker_dispatch.release(entry);
                Server.Processes.worker_process_replace(server, process);
            }
        }

        const named_unknown_format = "worker .{s} named action {d} (.{s}), which its " ++
            "source does not name";
        const named_not_json_format = "worker .{s} named .{s} with data that is not JSON";

        comptime {
            @setEvalBranchQuota(project_shapes.branches_max);
            var longest: usize = 0;
            for (std.meta.fieldNames(App.Operation)) |name| longest = @max(longest, name.len);
            // The text of a named operation refused (`named_take`) fits
            // a record's: two names, a number of five digits at most.
            assert(named_unknown_format.len + 2 * longest + 5 <= protocol.failure_text_max);
            assert(named_not_json_format.len + 2 * longest <= protocol.failure_text_max);
            // Every name the failure body may carry is within the bound
            // it is sized by (`protocol.worker_failure_body_max`).
            assert(longest <= protocol.operation_name_max);
        }

        /// A run that named an operation: taken if the worker's source
        /// names it (I6: `App.worker_names`, the build's table) and its
        /// data is JSON (`json_check.zig`), else the run failed
        /// (`answer_violation`): a value that is no operation, one this
        /// worker does not name, or data that is not JSON is one the
        /// SDK should have refused (`action.ts` writes the data with
        /// `JSON.stringify`). Data that is not JSON would fail the named
        /// operation and then its failure operation, which is given it
        /// as `named`, every time it was sent: a dispatch held for good.
        fn named_take(server: *Server, entry: *const WorkerDispatch.Entry, call_ticks: u32) void {
            assert(entry.result_kind == .named);
            assert(entry.run_failure == .none);
            assert(entry.result_operation != 0);
            const id = entry.dispatch_id();
            const worker: App.Operation = @enumFromInt(server.pending_index.find(id).?.operation);
            assert(worker.is_worker());
            const value = entry.result_operation;
            const target = project_shapes.operation_from_value(App.Operation, value);
            if (target) |operation| {
                if (App.worker_names(worker, operation) and
                    !json_check.valid(entry.result_data_slice()))
                {
                    var not_json_buf: [protocol.failure_text_max]u8 = undefined;
                    const not_json = std.fmt.bufPrint(&not_json_buf, named_not_json_format, .{
                        @tagName(worker),
                        @tagName(operation),
                    }) catch unreachable; // The comptime block above.
                    run_end(
                        server,
                        id,
                        .{ .failed = .{ .ended = .threw } },
                        "",
                        .answer_violation,
                        not_json,
                        call_ticks,
                    );
                    return;
                }
                if (App.worker_names(worker, operation)) {
                    // Pair: the build gives a worker only targets that
                    // can be submitted (I12).
                    assert(App.is_submitted(operation));
                    assert(operation.is_mutation());
                    run_end(
                        server,
                        id,
                        .{ .named = .{ .operation = value, .id = entry.result_id } },
                        entry.result_data_slice(),
                        null,
                        "",
                        call_ticks,
                    );
                    return;
                }
            }
            var text_buf: [protocol.failure_text_max]u8 = undefined;
            const text = std.fmt.bufPrint(&text_buf, named_unknown_format, .{
                @tagName(worker),
                value,
                if (target) |operation| @tagName(operation) else "none",
            }) catch unreachable; // The comptime block above.
            run_end(
                server,
                id,
                .{ .failed = .{ .ended = .threw } },
                "",
                .answer_violation,
                text,
                call_ticks,
            );
        }

        /// The end of one run: the pending dispatch is `ended` (I3:
        /// once), and the worker slot is done with it: nothing that
        /// arrives later for the run is read. A failed run has a
        /// failure record and a warning, `cause` saying why, and the
        /// dispatch keeps the same words for its failure operation
        /// (`failure_reason`); any other end is not a failure, and has
        /// none of these. `data` is a named operation's, else empty.
        fn run_end(
            server: *Server,
            id: pd.DispatchId,
            end: pd.PendingDispatch.End,
            data: []const u8,
            cause: ?failure_record.Cause,
            text: []const u8,
            call_ticks: u32,
        ) void {
            assert(id.valid());
            assert(text.len <= protocol.failure_text_max);
            assert((cause != null) == (end == .failed));
            if (cause == null) assert(text.len == 0);
            assert((data.len > 0) == (end == .named));
            const dispatch = server.pending_index.find_mut(id).?;
            assert(dispatch.state == .running);
            assert(!dispatch.recovered);
            assert(!dispatch.in_slot);
            if (cause) |failed_cause| {
                // Here, so that a run that did not fail does not fill it.
                var reason_buf: [protocol.failure_text_max]u8 = undefined;
                dispatch.end_set(end, failure_reason(&reason_buf, failed_cause, text));
            } else {
                dispatch.end_set(end, data);
            }
            assert(dispatch.state == .ended);
            // Recorded as it is set: a restart submits what the run came
            // to. A run that named none is resolved by entry 3 in the
            // poll that took it (`submitted_start`).
            if (end != .none) run_ended_append(server, dispatch);
            const worker: App.Operation = @enumFromInt(dispatch.operation);
            assert(worker.is_worker());
            switch (end) {
                .none => log.debug("ref={x:0>32}: worker .{s} (dispatch op={d} index={d}): " ++
                    "ended, naming no action", .{
                    dispatch.reference,
                    @tagName(worker),
                    id.op,
                    id.index,
                }),
                .named => |named| log.debug("ref={x:0>32}: worker .{s} (dispatch op={d} " ++
                    "index={d}): ended, naming .{s}", .{
                    dispatch.reference,
                    @tagName(worker),
                    id.op,
                    id.index,
                    @tagName(@as(App.Operation, @enumFromInt(named.operation))),
                }),
                .failed => {
                    Server.Failures.worker_run_failed(server, .{
                        .reference = dispatch.reference,
                        .operation = worker,
                        .dispatch_op = id.op,
                        .dispatch_index = id.index,
                        .attempt = 1,
                        .call_ticks = call_ticks,
                    }, cause.?, text);
                    log.mark.warn("ref={x:0>32}: error[{s}]: worker .{s} (dispatch op={d} " ++
                        "index={d}): {}. Its failure action .{s} is submitted", .{
                        dispatch.reference,
                        @tagName(cause.?),
                        @tagName(worker),
                        id.op,
                        id.index,
                        failure_words.Line{
                            .cause = cause.?,
                            .text = text,
                            .saved = failure_words.saved(.failed),
                        },
                        @tagName(App.worker_failure(worker)),
                    });
                },
            }
        }

        /// The dispatch's end into the log (entry 5), outside any
        /// transaction, at the server's time: a named end, a failure, or
        /// a named end failed for good with what it named
        /// (`end_fail_named`). With no log (test servers) nothing; with
        /// the log off it takes its place unwritten, and a restart ends
        /// the dispatch `no_answer`.
        fn run_ended_append(server: *Server, dispatch: *const pd.PendingDispatch) void {
            assert(dispatch.state == .ended);
            assert(dispatch.end != .none);
            assert(dispatch.reference != 0);
            const wal = server.wal orelse return;
            assert(server.state_machine.now_ms > 0);
            const op_before = wal.op;
            const written = wal.append_run_ended(
                @enumFromInt(dispatch.operation),
                @divFloor(server.state_machine.now_ms, std.time.ms_per_s),
                dispatch.id,
                .{
                    .reference = dispatch.reference,
                    .end = dispatch.end,
                    .data = dispatch.end_data_slice(),
                },
                &server.wal_scratch,
            );
            // Pair: the entry appended is kind 5, naming this dispatch.
            assert(wal.op == op_before + @intFromBool(written));
            // No room for it: the end is kept here, and what it came to is
            // submitted when saves are taken again. Only a server that
            // ends before that has lost it (`no_answer`).
            if (!written) Server.Saving.log_found_full(server);
        }

        /// Why a run failed, as its failure operation is told it: what
        /// the worker said (`text`), or the server's words where the
        /// worker said nothing, with what `text` adds to them.
        fn failure_reason(
            buffer: *[protocol.failure_text_max]u8,
            cause: failure_record.Cause,
            text: []const u8,
        ) []const u8 {
            if (cause.answered_by_sidecar() and text.len > 0) return text;
            var stream = std.io.fixedBufferStream(buffer);
            const writer = stream.writer();
            // A full buffer cuts it: the record holds the text whole.
            if (text.len == 0) {
                writer.writeAll(cause_said(cause)) catch {};
            } else {
                writer.print("{s}: {s}", .{ cause_said(cause), text }) catch {};
            }
            assert(stream.pos > 0);
            return protocol.text_stopped(stream.getWritten());
        }

        /// Why a run failed, in the words its failure action is given.
        fn cause_said(cause: failure_record.Cause) []const u8 {
            return switch (cause) {
                .worker_failed => "it stopped with an error",
                .sidecar_assertion => "an assertion failed",
                .sidecar_limit => "its SDK refused a limit at the call",
                .sidecar_call_unreadable => "its SDK could not read its CALL",
                .worker_deadline => "it is stopped",
                .worker_process_ended => "its process ended while it ran",
                .worker_queries_too_many => "it asked more queries than a worker may",
                .answer_violation => "its answer is not one a worker may give",
                else => unreachable,
            };
        }

        /// Deadlines. A run past its timeout ends `no_answer` now (its
        /// failure operation can be submitted at once) and its process
        /// is told to stop (`run_stop`). A process that has not finished
        /// with its slot within the grace (`constants.worker_stop_grace_ticks`) is
        /// killed: asked for once (I9), and its connection's close frees
        /// the entry (`workers_of_ended_process`).
        pub fn check_worker_deadlines(server: *Server) void {
            assert(server.sidecar_bus_wired);
            // Bounded: each pass moves one entry out of `in_flight`.
            while (server.worker_dispatch.expire_past_deadline(server.tick_count)) |entry| {
                assert(entry.state == .in_flight);
                const id = entry.dispatch_id();
                const worker: App.Operation =
                    @enumFromInt(server.pending_index.find(id).?.operation);
                assert(entry.timeout_ticks == App.worker_timeout_ticks(worker));
                const call_ticks = server.tick_count -% entry.dispatched_tick;
                assert(call_ticks >= entry.timeout_ticks);
                const deadline_words = "it did not end within its `// timeout`, ";
                var text_buf: [deadline_words.len + 20 + " ms".len]u8 = undefined;
                const text = std.fmt.bufPrint(&text_buf, deadline_words ++ "{d} ms", .{
                    @as(u64, entry.timeout_ticks) * constants.tick_ms,
                }) catch unreachable; // A u64 has 20 digits at most.
                run_stop(server, entry, .no_answer, .worker_deadline, text, call_ticks);
            }
            // Bounded: each pass marks one entry `kill_asked`.
            while (server.worker_dispatch.stop_overdue(server.tick_count)) |entry| {
                assert(entry.state == .stopping);
                assert(entry.kill_asked);
                // The run's end is its deadline, or a query cut short;
                // the words are the deadline's, which
                // `project_tests.zig` waits for.
                log.mark.warn("ref={x:0>32}: worker .{s}: its process did not stop within " ++
                    "{d} ms of its run's deadline: it is killed", .{
                    entry.reference,
                    entry.name(),
                    @as(u64, constants.worker_stop_grace_ticks) * constants.tick_ms,
                });
                Server.Processes.sidecar_kill_ask(server, entry.owner);
            }
        }

        /// The server ends a run without its process's word: its
        /// deadline passed, or it asked a query past its most, or handed
        /// the turn over with no QUERY. One way, whatever the reason: the
        /// run's end (failed, `ended`, with `cause` in its record), then
        /// its stop (`WorkerDispatch.stop`, `cancel = g`), and the entry
        /// waits, `stopping`, for the process to finish with its slot
        /// (`done = g`), close or be killed. Never released here: the process
        /// may still be in the run's function (I7, I8).
        fn run_stop(
            server: *Server,
            entry: *WorkerDispatch.Entry,
            ended: protocol.WorkerEnded,
            cause: failure_record.Cause,
            text: []const u8,
            call_ticks: u32,
        ) void {
            assert(entry.state == .in_flight);
            comptime assert(constants.worker_stop_grace_ticks > 0);
            const end: pd.PendingDispatch.End = .{ .failed = .{ .ended = ended } };
            run_end(server, entry.dispatch_id(), end, "", cause, text, call_ticks);
            server.worker_dispatch.stop(
                entry,
                server.tick_count,
                constants.worker_stop_grace_ticks,
            );
            assert(entry.state == .stopping);
            assert(!server.worker_dispatch.idle(entry.owner));
        }

        /// Submit the operations of ended runs: for each dispatch that
        /// is owed (`PendingDispatch.owed`: ended, in no slot, not
        /// held), oldest dispatched first, by its id
        /// (the op of the log entry that dispatched it, then its place
        /// there: `submitted_next`), not by the index's order. Runs
        /// that named none first: each is resolved by entry 3, and
        /// nothing runs. Any other takes an idle pipeline slot and a ready request
        /// process, and joins the mutations' queue with its time
        /// (`Mutations.join`), as a request over two round trips does.
        /// With either missing, or a cron that writes waiting for the
        /// queue to empty, it waits, and is tried again on the next
        /// poll or when a mutation ends. With the queue empty it goes
        /// before that one. Nothing while the log is off (`log_off`).
        /// Called where a slot or a process may have come free
        /// (`poll_sidecar`, `Mutations.resume_waiting`).
        pub fn submitted_start(server: *Server) void {
            assert(server.sidecar_bus_wired);
            assert(!server.commit_dispatch_entered);
            // A server that waits to stop begins nothing (`stop_wait.zig`).
            if (server.stopping) return;
            if (comptime !App.has_workers) return;
            if (log_off(server)) return;
            // Its operation saves, whatever it is (`server_saves.zig`).
            if (server.saves.refusal() != null) return;
            // Runs that named none need neither a slot nor a process:
            // resolved first, so that none waits behind an operation
            // that does. Bounded: each pass resolves one, and the last
            // finds none.
            for (0..server.pending_index.entries.len + 1) |_| {
                const dispatch = submitted_next(server, .none) orelse break;
                log.debug("worker op={d} index={d}: named no action: resolved", .{
                    dispatch.id.op,
                    dispatch.id.index,
                });
                // A copy: `dispatch.id` is in the index, which the
                // resolve reorders, and Zig may pass an argument by
                // reference.
                const id: pd.DispatchId = .{ .op = dispatch.id.op, .index = dispatch.id.index };
                if (!dispatch_end(server, id, .run_named_none)) return;
            } else unreachable;
            // Bounded: each pass puts one in a slot, which is not
            // looked at again.
            for (0..server.pending_index.entries.len) |_| {
                if (submitted_held(server)) return;
                const dispatch = submitted_next(server, .operation) orelse return;
                assert(dispatch.owed());
                assert(dispatch.end != .none);
                if (!submitted_send(server, dispatch)) return;
                assert(dispatch.in_slot);
                server.mutation_waiting_owed = server.mutation_waiting_head != null;
            }
        }

        /// A submitted operation joins the mutations' queue later: after
        /// a cron that writes, which waits for those in flight to end;
        /// or after the first of the connections that wait to join it,
        /// when one was started before that one already.
        ///
        /// So the two take turns. Held back by every connection that
        /// waits, a submitted operation would wait for as long as
        /// requests keep coming, for under load the queue is never seen
        /// empty. Held back by none, operations whose handles each
        /// dispatch the next worker could keep a write of one trip out
        /// for ever, which with no two-trip one behind it starts only
        /// when the queue is empty (`Mutations.waiting_may_start`).
        fn submitted_held(server: *const Server) bool {
            if (server.mutation_queue.count > 0 and server.mutation_cron_waits) return true;
            return server.mutation_waiting_owed and server.mutation_waiting_head != null;
        }

        /// The oldest owed dispatch whose run named none, or the oldest
        /// whose did not (or failed), or null.
        fn submitted_next(
            server: *Server,
            comptime kind: enum { none, operation },
        ) ?*pd.PendingDispatch {
            const index = server.pending_index;
            var oldest: ?*pd.PendingDispatch = null;
            for (index.entries[0..index.len]) |*dispatch| {
                if (!dispatch.owed()) continue;
                if ((dispatch.end == .none) != (kind == .none)) continue;
                if (oldest) |other| {
                    if (!dispatch.id.older(other.id)) continue;
                }
                oldest = dispatch;
            }
            return oldest;
        }

        /// The operation submitted for an ended run, in an idle slot:
        /// the one the run named, with its id and data, or the worker's
        /// failure operation, with the dispatched id and the failure
        /// data (`submitted_message`). Its first CALL is
        /// `submitted_prefetch`, whose RESULT is its prefetch's
        /// declarations (`submitted_prefetch_result`); from there it
        /// goes the way a request's does after its route result
        /// (`.execute_route_prefetch`). False, with nothing taken, when
        /// no slot is idle, no request process is ready, or the bus has
        /// no room; true with the CALL out.
        fn submitted_send(server: *Server, dispatch: *pd.PendingDispatch) bool {
            assert(dispatch.owed());
            assert(dispatch.end != .none);
            assert(dispatch.reference != 0);
            assert(!log_off(server));
            assert(!submitted_held(server));
            // Read-only scans and checks first: on a miss nothing is
            // taken, and no log (every slot busy is ordinary load, a
            // sidecar that is down misses every time, and this runs on
            // each pass of the event loop).
            const slot = server.acquire_idle_slot() orelse return false;
            const channel = server.ready_channel() orelse return false;
            const bus = &server.shm_bus;
            if (!bus.is_connection_ready(0) or !bus.can_send_to(0)) return false;
            assert(slot.stage == .idle);
            assert(slot.kind == .none);
            assert(slot.channel == null);
            assert(channel.role == .requests);

            assert(!slot.msg_set);
            const body_len = submitted_message(dispatch, slot.msg_memory);
            submitted_slot_take(server, slot, channel, dispatch, body_len);
            assert(dispatch.in_slot);
            // The bus was ready and had room (above, and nothing has
            // sent since).
            server.send_submitted_prefetch_for_slot(slot);
            return true;
        }

        const named_failed_words = "it named an action that did not commit: .";
        const reason_unlogged = "not known: the run ended under an older server, whose log " ++
            "does not say why";

        /// The message of the operation submitted for `dispatch` into
        /// `msg`, and its body's length:
        ///
        /// |           | named                | failed                        |
        /// |-----------|----------------------|-------------------------------|
        /// | operation | the one named        | `App.worker_failure(worker)`  |
        /// | id        | the one named        | the dispatched id             |
        /// | body      | the run's data       | `pd.failure_body_build(...)`  |
        ///
        /// A failure that follows a named operation that did not commit
        /// carries what was named (`named` in the body, gap 2).
        fn submitted_message(dispatch: *const pd.PendingDispatch, msg: *App.Message) usize {
            assert(dispatch.state == .ended);
            const worker: App.Operation = @enumFromInt(dispatch.operation);
            assert(worker.is_worker());
            var failure_body: [protocol.worker_failure_body_max]u8 = undefined;
            var reason_buf: [named_failed_words.len + protocol.operation_name_max]u8 = undefined;
            var operation: App.Operation = .root;
            var id: u128 = 0;
            const body: []const u8 = switch (dispatch.end) {
                .none => unreachable,
                .named => |named| body: {
                    operation = @enumFromInt(named.operation);
                    id = named.id;
                    break :body dispatch.end_data_slice();
                },
                .failed => |failed| body: {
                    operation = App.worker_failure(worker);
                    id = dispatch.entity_id();
                    const named: ?pd.FailureNamed = if (failed.named) |call| .{
                        .operation = @tagName(@as(App.Operation, @enumFromInt(call.operation))),
                        .id = call.id,
                        .data = dispatch.end_data_slice(),
                    } else null;
                    // What the named operation met is its own record's:
                    // this one failed only in that it did not commit.
                    const reason = if (named) |call|
                        std.fmt.bufPrint(&reason_buf, named_failed_words ++ "{s}", .{
                            call.operation,
                        }) catch unreachable // The names are at most `operation_name_max`.
                    else if (dispatch.end_data_slice().len > 0)
                        dispatch.end_data_slice()
                    else
                        reason_unlogged;
                    const len = pd.failure_body_build(
                        &failure_body,
                        dispatch.name_slice(),
                        failed.ended,
                        reason,
                        dispatch.body_slice(),
                        named,
                    );
                    break :body failure_body[0..len];
                },
            };
            // I5: what may be submitted. I11: the body fits.
            assert(App.is_submitted(operation));
            assert(operation.is_mutation());
            assert(!operation.is_worker());
            assert(!App.is_cron(operation));
            // I11: the body fits: the framework sizes a project's message
            // for the largest failure body (`app.zig`).
            comptime assert(App.body_max >= protocol.worker_failure_body_max);
            assert(body.len <= App.body_max);
            msg.set_bytes(operation, id, body);
            return body.len;
        }

        /// Take `slot`, whose memory holds the message
        /// (`submitted_message`), for the operation submitted for
        /// `dispatch`: no connection, no identity, no route (I5); its own time,
        /// reference and seed, as a cron's run takes them; the dispatch
        /// it resolves, which no other slot serves (I4).
        fn submitted_slot_take(
            server: *Server,
            slot: *PipelineSlot,
            channel: *SidecarChannel,
            dispatch: *pd.PendingDispatch,
            body_len: usize,
        ) void {
            assert(slot.stage == .idle);
            assert(!dispatch.in_slot);
            assert(body_len <= App.body_max);
            slot.kind = .submitted;
            slot.channel = channel;
            slot.pending_since = server.tick_count;
            // An operation of its own, with its own time. It writes, and
            // reads its rows after its first CALL.
            assert(slot.now_us == 0);
            slot.now_us = server.state_machine.now_us;
            Server.Failures.slot_reference_take(server, slot);
            Server.Mutations.join(server, slot);
            assert(!slot.msg_set);
            slot.msg_set = true;
            const msg = slot.msg();
            slot.sidecar.operation = msg.operation;
            slot.sidecar.is_mutation = true;
            slot.sidecar.body_len = @intCast(body_len);
            slot.sidecar.worker_completes_op = dispatch.id.op;
            slot.sidecar.worker_completes_index = dispatch.id.index;
            slot.sidecar.worker_failure = dispatch.end == .failed;
            // Its number among this server's submissions for the
            // dispatch: the record's attempt.
            dispatch.submissions +|= 1;
            slot.sidecar.worker_attempt = dispatch.submissions;
            dispatch.in_slot = true;
            assert(slot.connection == null);
            assert(slot.identity == null);
            assert(!slot.sidecar.route_requested);
            log.debug("ref={x:0>32}: worker .{s} (dispatch op={d} index={d}): submits .{s}", .{
                slot.reference,
                @tagName(@as(App.Operation, @enumFromInt(dispatch.operation))),
                dispatch.id.op,
                dispatch.id.index,
                @tagName(msg.operation),
            });
        }

        /// The RESULT of a submitted operation's `submitted_prefetch`
        /// CALL: its prefetch's declarations. Null when taken: the slot
        /// goes on to `.execute_route_prefetch`, where it waits for the
        /// mutation turn as a routed mutation does. Otherwise what the
        /// slot is cancelled with (`shm_route_result`). The same for a
        /// cron whose prefetch the sidecar runs (`cron_run_declare`).
        pub fn submitted_prefetch_result(
            server: *Server,
            slot: *PipelineSlot,
            data: []const u8,
        ) ?CancelOutcome {
            assert(slot.kind == .submitted or slot.kind == .cron);
            assert(slot.stage == .route_prefetch_pending);
            assert(slot.sidecar.is_mutation == slot.sidecar.operation.is_mutation());
            assert((slot.sidecar.worker_completes_op != 0) == (slot.kind == .submitted));
            assert(Server.Mutations.queued(server, slot) == slot.sidecar.is_mutation);
            assert(slot.msg().operation == slot.sidecar.operation);
            if (SidecarAnswer.parse_submitted_prefetch(
                &slot.sidecar,
                data,
                slot.reference,
            )) |refusal| {
                return switch (refusal) {
                    .violation => .violation,
                    .failed => .failed,
                };
            }
            return null;
        }

        /// The slot of a submitted operation is being let go and did not
        /// commit: decide what becomes of its dispatch, by why
        /// (`cause`, the one its failure record and warning give), by
        /// the cause's kind (`failure_record.kind_of`), the one table
        /// the record uses too (`docs/internal/lifecycles.md`):
        ///
        /// | why                     | failure operation    | named operation          |
        /// |-------------------------|----------------------|--------------------------|
        /// | not its doing (infra.)  | lost: sent again; at | lost: sent again; at the |
        /// |                         | the most, held       | most, `end_fail_named`   |
        /// | `no_log`                | waits for a restart  | waits for a restart      |
        /// | no save is taken now    | waits until one is   | waits until one is       |
        /// | answered and refused    | held                 | `end_fail_named`         |
        ///
        /// The time limit is not its doing: one request process runs
        /// many CALLs on one thread, and the slot that takes the blame
        /// need not be the one at fault. Never `no_room`: its operation
        /// takes the place of the dispatch it resolves
        /// (`dispatches_have_room`), so no row of the table leaves the
        /// dispatch waiting for another's end. Called by `cancel_slot`,
        /// before the reset (`pipeline_reset` asserts it was).
        pub fn submitted_let_go(
            server: *Server,
            slot: *PipelineSlot,
            cause: failure_record.Cause,
        ) void {
            assert(slot.kind == .submitted);
            assert(slot.sidecar.worker_completes_op != 0);
            assert(!slot.sidecar.worker_committed);
            const id: pd.DispatchId = .{
                .op = slot.sidecar.worker_completes_op,
                .index = slot.sidecar.worker_completes_index,
            };
            const dispatch = server.pending_index.find_mut(id).?;
            assert(dispatch.state == .ended);
            assert(dispatch.end != .none);
            // I4: this slot is the one that serves it.
            assert(dispatch.in_slot);
            assert(!dispatch.held);
            assert((dispatch.end == .failed) == slot.sidecar.worker_failure);
            dispatch.in_slot = false;
            switch (cause) {
                // Its operation takes the place it resolves.
                .no_room => unreachable,
                // Nothing is sent while the log is off: the restart
                // sends it (`log_off`).
                .no_log => assert(log_off(server)),
                // Owed still, in the index, whose places bound them: it is
                // sent when saves are taken again (`submitted_start`), and
                // this one is not counted against it.
                else => if (Server.Saving.waits(server, cause)) {
                    log.debug("worker op={d} index={d}: waits until saves are taken", .{
                        id.op, id.index,
                    });
                } else switch (failure_record.kind_of(cause)) {
                    .infrastructure => submitted_lost(server, slot, dispatch, cause),
                    .application, .limit, .protocol => submitted_refused(server, slot, dispatch),
                },
            }
            assert(!dispatch.in_slot);
            dispatch.invariants();
        }

        /// Lost, not by its doing: sent again, until the second loss.
        fn submitted_lost(
            server: *Server,
            slot: *const PipelineSlot,
            dispatch: *pd.PendingDispatch,
            cause: failure_record.Cause,
        ) void {
            // A slot's causes of this kind: a CALL not sent, its process
            // closed or past the time limit, the marker not written, the
            // database locked, full or failing.
            assert(cause == .send_failed or cause == .sidecar_closed or
                cause == .time_limit or cause == .commit_failed or
                cause == .database_locked or cause == .disk_full or
                cause == .database_fault or cause == .database_not_writable or
                cause == .database_damaged or cause == .not_a_database);
            assert(dispatch.lost < constants.submitted_lost_max);
            dispatch.lost += 1;
            if (dispatch.lost < constants.submitted_lost_max) {
                log.mark.warn("ref={x:0>32}: .{s} for worker .{s} (dispatch op={d} " ++
                    "index={d}) was lost ({s}), {d} of {d}: it is sent again", .{
                    slot.reference,
                    @tagName(slot.sidecar.operation),
                    @tagName(@as(App.Operation, @enumFromInt(dispatch.operation))),
                    dispatch.id.op,
                    dispatch.id.index,
                    @tagName(cause),
                    dispatch.lost,
                    constants.submitted_lost_max,
                });
                return;
            }
            submitted_refused(server, slot, dispatch);
        }

        /// Answered and refused, or lost for the last time: a named
        /// operation's run ends `operation_failed`, with what it named
        /// kept, and its failure operation is owed; a failure operation
        /// is held.
        fn submitted_refused(
            server: *Server,
            slot: *const PipelineSlot,
            dispatch: *pd.PendingDispatch,
        ) void {
            const worker: App.Operation = @enumFromInt(dispatch.operation);
            switch (dispatch.end) {
                .none => unreachable,
                .named => |named| {
                    assert(!slot.sidecar.worker_failure);
                    assert(@intFromEnum(slot.sidecar.operation) == named.operation);
                    dispatch.end_fail_named();
                    run_ended_append(server, dispatch);
                    log.mark.warn("ref={x:0>32}: .{s}, named by worker .{s} (dispatch op={d} " ++
                        "index={d}), did not commit: its failure action .{s} is submitted " ++
                        "in its place, given what was named", .{
                        slot.reference,
                        @tagName(slot.sidecar.operation),
                        @tagName(worker),
                        dispatch.id.op,
                        dispatch.id.index,
                        @tagName(App.worker_failure(worker)),
                    });
                },
                .failed => |failed| {
                    assert(slot.sidecar.worker_failure);
                    assert(slot.sidecar.operation == App.worker_failure(worker));
                    const fingerprint = slot.channel.?.handlers_fingerprint;
                    dispatch.hold(fingerprint);
                    // An error: a failure that is not recorded yet. Its
                    // worker may have done its work. A test that makes
                    // this happen expects it by its mark (`marks.zig`);
                    // the slot's failure record says why it was refused.
                    log.mark.err("ref={x:0>32}: dispatch held: worker .{s} (dispatch op={d} " ++
                        "index={d}) ended {s}, and its failure action .{s} did not " ++
                        "commit. It is sent again when request processes with other code " ++
                        "pair (handlers={x:0>32} refused it), or the server restarts", .{
                        slot.reference,
                        @tagName(worker),
                        dispatch.id.op,
                        dispatch.id.index,
                        @tagName(failed.ended),
                        @tagName(slot.sidecar.operation),
                        fingerprint,
                    });
                },
            }
        }

        /// A request process paired with the handlers' fingerprint
        /// `fingerprint`: every dispatch held by a process with other
        /// code is released, and its failure operation is owed again
        /// (`PendingDispatch.release`): a deploy, or a `dev` edit, that
        /// fixes it records the failure, with no restart.
        pub fn held_release(server: *Server, fingerprint: u128) void {
            const index = server.pending_index;
            for (index.entries[0..index.len]) |*dispatch| {
                if (!dispatch.held) continue;
                if (dispatch.held_fingerprint == fingerprint) continue;
                log.mark.info("ref={x:0>32}: dispatch released: worker .{s} (dispatch op={d} " ++
                    "index={d}): a request process with other code paired " ++
                    "(handlers={x:0>32}): its failure action is sent again", .{
                    dispatch.reference,
                    @tagName(@as(App.Operation, @enumFromInt(dispatch.operation))),
                    dispatch.id.op,
                    dispatch.id.index,
                    fingerprint,
                });
                dispatch.release();
            }
        }

        /// No dispatch is owed that `submitted_send` could send now:
        /// after `submitted_start`, an owed dispatch implies that a
        /// mutation waits for those in flight to end, no pipeline slot
        /// is idle, no request process is ready, the bus cannot take the
        /// CALL, the log is off, no save is taken, or the server waits
        /// to stop and begins nothing. Needs no history.
        pub fn submitted_owed_check(server: *Server) void {
            comptime assert(constants.verify);
            if (comptime !App.has_workers) return;
            if (server.stopping) return;
            const index = server.pending_index;
            const owed = for (index.entries[0..index.len]) |*dispatch| {
                if (dispatch.owed()) break dispatch;
            } else return;
            if (log_off(server)) return;
            if (server.saves.refusal() != null) return;
            assert(owed.end != .none); // Resolved by `submitted_start`.
            if (submitted_held(server)) return;
            const bus = &server.shm_bus;
            assert(server.acquire_idle_slot() == null or server.ready_channel() == null or
                !bus.is_connection_ready(0) or !bus.can_send_to(0));
        }

        /// A dispatch resolved by an entry of its own, outside any
        /// operation's transaction: entry 3 (its run named none).
        /// Written in the log, so that a restart does not end it again,
        /// and resolved (I1). When the log stops taking writes at this
        /// one, it is not resolved: nothing worker-related takes effect
        /// without its entry, and the next start ends it as one the log
        /// left unfinished. Nor when the disk has no room for the entry:
        /// it is owed still, and ended when saves are taken again. False
        /// for either.
        fn dispatch_end(server: *Server, id: pd.DispatchId, end: wal_file.DispatchEnd) bool {
            assert(end == .run_named_none);
            const dispatch = server.pending_index.find(id).?;
            assert(dispatch.state == .ended);
            assert(!dispatch.in_slot);
            assert(dispatch.end == .none);
            assert(!log_off(server));
            const worker: App.Operation = @enumFromInt(dispatch.operation);
            if (server.wal) |wal| {
                // Not an operation's: the server's own record, at the
                // server's time.
                assert(server.state_machine.now_ms > 0);
                const written = wal.append_dispatch_end(
                    worker,
                    @divFloor(server.state_machine.now_ms, std.time.ms_per_s),
                    id,
                    end,
                    &server.wal_scratch,
                );
                if (!written) Server.Saving.log_found_full(server);
                if (!written or wal.disabled) return false;
            }
            server.pending_index.resolve(id);
            assert(server.pending_index.find(id) == null);
            // The server's own `Packing`, which is not public there.
            @import("server_packs.zig").ServerPacksType(App, Server).holds_end(server, id);
            return true;
        }

        /// Start the cron that is due, if one is and it can run now:
        /// a sidecar is ready, no cron runs (one at a time, server
        /// wide), an idle slot is free and, for a cron that writes
        /// whose rows the server reads now, no mutation is in flight.
        /// One whose prefetch the sidecar runs first
        /// (`cron_run_declare`) reads its rows when the turn is its
        /// own, as a submitted operation does. Otherwise it stays due, and nothing
        /// is taken. Tried where a submitted operation is, after it
        /// (`poll_sidecar`, `Mutations.resume_waiting`), and before the
        /// requests that wait to join the mutations' queue. A cron that
        /// writes and finds mutations in flight keeps others from joining
        /// them (`mutation_cron_waits`): it would otherwise wait for as
        /// long as requests keep coming.
        pub fn cron_try_start(server: *Server) void {
            assert(server.sidecar_bus_wired);
            assert(!server.commit_dispatch_entered);
            // A server that waits to stop begins nothing (`stop_wait.zig`).
            if (server.stopping) return;
            if (comptime App.crons.len == 0) return;
            server.mutation_cron_waits = false;
            const index = server.cron_schedule.next(server.tick_count) orelse return;
            const operation = App.crons[index];
            // A trial never sends the CALL of a cron its start did not
            // name: it is off in the schedule, which names none that is.
            assert(server.runs.given);
            assert(server.runs.runs.has(operation));
            const declares = App.prefetch_specs[@intFromEnum(operation)] == null;
            const barrier = operation.is_mutation() and !declares;
            // It stays due. One that only reads and comes after it waits
            // with it: it has nobody to show what it read.
            if (operation.is_mutation() and server.saves.refusal() != null) return;
            if (barrier and server.mutation_queue.count > 0) {
                server.mutation_cron_waits = true;
                return;
            }
            const slot = server.acquire_idle_slot() orelse return;
            const channel = server.ready_channel() orelse return;
            if (declares) {
                const bus = &server.shm_bus;
                if (!bus.is_connection_ready(0) or !bus.can_send_to(0)) return;
            }
            assert(slot.stage == .idle);
            assert(slot.kind == .none);
            assert(slot.channel == null);

            server.cron_schedule.start(index, server.tick_count);
            slot.kind = .cron;
            slot.cron_index = index;
            slot.channel = channel;
            slot.pending_since = server.tick_count;
            assert(slot.now_us == 0);
            slot.now_us = server.state_machine.now_us;
            Server.Failures.slot_reference_take(server, slot);
            if (barrier) {
                Server.Mutations.join_first(server, slot);
            } else if (operation.is_mutation()) {
                Server.Mutations.join(server, slot);
            }
            if (declares) {
                cron_run_declare(server, slot, operation);
            } else {
                cron_run_send(server, slot, operation);
            }
        }

        /// Send the first of a cron's two trips: a parameter of its
        /// prefetch is one only the handler's code can compute
        /// (`ctx.now - 86_400_000`), or the build could not read its
        /// queries, so the sidecar runs the prefetch and answers with
        /// its declarations (`submitted_prefetch_result`), as it does
        /// for an operation a worker submitted: the same CALL, with an
        /// id of zeros and no data. The bus has room (the caller).
        fn cron_run_declare(server: *Server, slot: *PipelineSlot, operation: App.Operation) void {
            assert(slot.kind == .cron);
            assert(slot.stage == .idle);
            assert(!slot.msg_set);
            assert(server.runs.runs.has(operation));
            // The prefetch is given `{}` for its data, as a request's is
            // whose route gives none: a CALL's body is JSON.
            const body = "{}";
            slot.msg_memory.set_bytes(operation, 0, body);
            slot.msg_set = true;
            slot.sidecar.operation = operation;
            slot.sidecar.is_mutation = operation.is_mutation();
            slot.sidecar.body_len = body.len;
            server.send_submitted_prefetch_for_slot(slot);
        }

        /// Run a cron's prefetch, as its spec says (every parameter is
        /// the time or a number: `project.cron_intervals_check`), and
        /// send the handle_render CALL a request whose route has run
        /// would have: no route, no body, an id of zeros, the rows. A
        /// query that fails, or a CALL that cannot be sent, fails the
        /// run, and its slot is let go.
        fn cron_run_send(server: *Server, slot: *PipelineSlot, operation: App.Operation) void {
            assert(slot.kind == .cron);
            assert(slot.stage == .idle);
            assert(server.runs.runs.has(operation));
            const spec = &App.prefetch_specs[@intFromEnum(operation)].?;
            assert(!slot.msg_set);
            const msg = slot.msg_memory;
            msg.set_bytes(operation, 0, "");

            const sd = @import("sidecar_dispatch.zig");
            const rows = server.call_rows.acquire(u8, HandleRender.rows_max);
            defer server.call_rows.release(u8, rows);

            var params_buf: [sd.handle_render_params_max]u8 = undefined;
            const no_path_params: @import("parse.zig").RouteParams = .{};
            var failure: Server.Prefetch.Failure = .{};
            const prefetched = Server.Prefetch.execute_prefetch_queries(
                server.state_machine.storage,
                spec,
                msg,
                &Server.operation_context(slot),
                &no_path_params,
                "",
                "",
                rows[0..HandleRender.rows_max],
                &params_buf,
                slot.reference,
                &failure,
            );
            const sent = if (prefetched) |result| server.send_combined_for_slot(
                slot,
                null,
                rows[0..result.rows_len],
                result.row_set_count,
            ) else false;
            if (!sent) {
                Server.Failures.cron_unsent(
                    server,
                    slot,
                    operation,
                    if (prefetched == null) failure.told() else .{ .cause = .send_failed },
                );
                // Its query's failure is logged where it ran; a CALL
                // not sent (the shared memory is not set up) is a
                // failure as well, and it waits as one does. Its slot
                // is not cancelled: counted here (`failure_count`).
                server.tracer.count(.{ .cron_runs_by_failure = .{ .outcome = .failed } }, 1);
                cron_run_end(server, slot, .failed);
                server.pipeline_reset(slot);
            }
        }

        /// Tell the schedule a cron's run has ended, and log it: a run
        /// that ended is debug, with its handler's status (which goes
        /// nowhere else) and how long it took; a failure and a refusal
        /// for room are warnings, with when it runs next. Why a run
        /// failed is logged where it failed. Called before the slot is
        /// let go (`pipeline_reset` asserts it).
        pub fn cron_run_end(
            server: *Server,
            slot: *const PipelineSlot,
            outcome: cron.Outcome,
        ) void {
            // A project with no crons has no cron slot.
            if (comptime App.crons.len == 0) unreachable;
            assert(slot.kind == .cron);
            assert(slot.stage != .idle or outcome == .failed);
            const index = slot.cron_index.?;
            assert(server.cron_schedule.running.? == index);
            const name = @tagName(App.crons[index]);
            const finished = server.cron_schedule.finish(index, server.tick_count, outcome);
            assert(server.cron_schedule.running == null);
            const wait_ms = @as(u64, finished.wait_ticks) * constants.tick_ms;
            switch (outcome) {
                .applied => log.debug("ref={x:0>32}: cron .{s}: {s}, {d} ticks", .{
                    slot.reference,
                    name,
                    @tagName(slot.sidecar.handle_status),
                    finished.duration_ticks,
                }),
                .failed => log.mark.warn("ref={x:0>32}: cron .{s}: failed, {d} in a row; it " ++
                    "runs again in {d} ms", .{ slot.reference, name, finished.failures, wait_ms }),
                .unsaved => log.debug("ref={x:0>32}: cron .{s}: runs again when saves are " ++
                    "taken", .{ slot.reference, name }),
                .no_room => log.mark.warn("ref={x:0>32}: cron .{s}: its answer was refused " ++
                    "for what the server lacks now (a place for its workers or a buffer, or " ++
                    "a log to record its workers in), nothing applied; it runs again in {d} " ++
                    "ms", .{
                    slot.reference,
                    name,
                    wait_ms,
                }),
            }
        }
    };
}
