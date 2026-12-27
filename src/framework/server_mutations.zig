//! The server's mutations: the time each is given, the queue they commit
//! in, and the mutation turn (`docs/internal/decision-mutation-turn.md`,
//! `docs/internal/decision-operation-time.md`).
//!
//! An operation that may write is given its time before any of its code
//! runs and before its first CALL goes out (`issue`): the clock's, or one
//! microsecond after the last one given, whichever is later. Its slot
//! joins the queue then, in the order of the times, and leaves it when
//! its operation is over, however it ended. The turn, to read the rows it
//! writes from and to commit, goes only to the first in the queue
//! (`turn_take`). So the mutations that commit do so in the order of
//! their times, and every phase and every CALL of one operation has one
//! time, fixed before the first.
//!
//! A mutation on two round trips runs its `route` and `prefetch` before
//! it needs a row, so several run them at once and wait for the turn
//! after (`join`). One that reads its rows before its first CALL (one
//! round trip, a Zig handler, a cron that writes) has nothing to do
//! before it has the turn: a barrier. What comes after one waits behind
//! it, or a steady load of the others would keep it from ever starting.
//!
//! So that a barrier does not keep the first trips behind it from
//! running, one with a two-trip mutation right behind it is given its
//! time and place while others are in flight, and waits for the turn in a
//! slot (`waiting_may_start`, `turn_wait`); any other waits on its
//! connection, and a cron as due, until no mutation is in flight.
//!
//! It owns the times, the queue and the turn; what a mutation does with
//! the turn is the pipeline's (`server.zig`). Functions that take the
//! server (`Server.Mutations`), as `server_workers.zig`'s do.

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const project_shapes = @import("project.zig");
const http = @import("http.zig");
const parse = @import("parse.zig");
const marks = @import("marks.zig");
// The server's scope: these lines are the server's, wherever they are.
const log = marks.wrap_log(std.log.scoped(.server));

/// The slots of the mutations in flight, in the order of their times. A
/// slot is in it at most once, so it holds every slot at the most.
///
/// Which slots it holds is kept as bits beside their order: a mutation
/// asks about its place some eight times, and what the server does
/// between one mutation's answer and the next one's CALL holds up every
/// one that waits. Searching the order each time took 450 instructions a
/// request (`docs/internal/decision-mutation-turn.md`, "Cost").
pub fn MutationQueueType(comptime slots_max: u8) type {
    comptime assert(slots_max > 0);
    // One bit for each slot.
    comptime assert(slots_max <= @bitSizeOf(u32));
    return struct {
        const Queue = @This();

        slots: [slots_max]u8 = undefined,
        count: u8 = 0,
        /// Bit `n`: slot `n` is in `slots[0..count]`.
        members: u32 = 0,

        pub fn first(queue: *const Queue) ?u8 {
            if (queue.count == 0) return null;
            return queue.slots[0];
        }

        pub fn last(queue: *const Queue) ?u8 {
            if (queue.count == 0) return null;
            return queue.slots[queue.count - 1];
        }

        pub fn holds(queue: *const Queue, slot: u8) bool {
            return queue.members & bit(slot) != 0;
        }

        fn push(queue: *Queue, slot: u8) void {
            assert(queue.count < slots_max);
            assert(!queue.holds(slot));
            queue.slots[queue.count] = slot;
            queue.count += 1;
            queue.members |= bit(slot);
            assert(@popCount(queue.members) == queue.count);
        }

        /// Take `slot` out, wherever it is; the others keep their order.
        fn remove(queue: *Queue, slot: u8) void {
            assert(queue.holds(slot));
            var at: u8 = 0;
            while (queue.slots[at] != slot) at += 1;
            assert(at < queue.count);
            for (at + 1..queue.count) |next| queue.slots[next - 1] = queue.slots[next];
            queue.count -= 1;
            queue.members &= ~bit(slot);
            assert(@popCount(queue.members) == queue.count);
        }

        fn bit(slot: u8) u32 {
            assert(slot < slots_max);
            return @as(u32, 1) << @intCast(slot);
        }
    };
}

pub fn ServerMutationsType(comptime App: type, comptime Server: type) type {
    return struct {
        const Connection = @typeInfo(@FieldType(Server, "connections")).pointer.child;
        const PipelineSlot = @typeInfo(@FieldType(Server, "pipeline_slots")).pointer.child;
        const Workers = Server.Workers;

        /// What a request needs of the queue, known before a CALL goes
        /// out (`request_kind`).
        pub const Kind = enum {
            /// No route of the request writes.
            read,
            /// It may write, and reads no row for it before the RESULT of
            /// its first CALL.
            two_trips,
            /// It writes, and reads its rows before its first CALL.
            barrier,
        };

        /// `matched` is the first operation the request's path matched,
        /// a sidecar's. A mutation whose prefetch the server can run is
        /// sent over one round trip, its rows with its first CALL. Any
        /// other takes two, and so does a read that shares its path with
        /// a mutation when its `route` declines (two routes can share a
        /// path, and the handlers' `route` functions tell which one
        /// answers): it is given a time and a place too, and leaves the
        /// queue when its route result says that it reads
        /// (`Server.shm_route_result`).
        pub fn request_kind(
            method: http.Method,
            path: []const u8,
            matched: App.Operation,
        ) Kind {
            assert(path.len > 0);
            if (matched.is_mutation()) {
                const index = @intFromEnum(matched);
                if (index < App.prefetch_specs.len and App.prefetch_specs[index] != null) {
                    return .barrier;
                }
                return .two_trips;
            }
            return if (path_may_write(method, path)) .two_trips else .read;
        }

        /// A route of the request's method that its path matches names a
        /// mutation. Which routes are mutations is known when the server
        /// is compiled: a GET, which the build lets no mutation have,
        /// costs nothing here.
        fn path_may_write(method: http.Method, path: []const u8) bool {
            const query_at = std.mem.indexOfScalar(u8, path, '?') orelse path.len;
            @setEvalBranchQuota(project_shapes.branches_max);
            switch (method) {
                inline else => |method_request| {
                    inline for (App.routes) |route| {
                        if (comptime route.method == method_request and
                            route.operation.is_mutation())
                        {
                            if (parse.match_route(path[0..query_at], route.pattern) != null) {
                                return true;
                            }
                        }
                    }
                },
            }
            return false;
        }

        /// A request of this kind that has not waited may be given its
        /// time now. A barrier that would find others in flight waits on
        /// its connection, where it holds no slot, until it is worth one
        /// (`waiting_may_start`).
        pub fn may_start(server: *const Server, kind: Kind) bool {
            assert(kind != .read);
            // A cron that writes is due and waits for the queue to empty
            // (`Workers.cron_try_start`).
            if (server.mutation_cron_waits) return false;
            if (server.mutation_waiting_head != null) return false;
            return kind == .two_trips or server.mutation_queue.count == 0;
        }

        /// The first of the connections that wait may be given its time
        /// and a slot now.
        ///
        /// With no mutation in flight: once a slot is free. With some, a
        /// two-trip mutation starts its first trip beside them, and a
        /// barrier may take its place to wait for the turn in a slot. It
        /// does that only for the sake of a two-trip mutation right
        /// behind it, whose first trip can then run beside those before
        /// it: with no such one there is nothing to gain, and the slot is
        /// better left to a read. So it takes two free slots, and at most
        /// half of them all ever wait so.
        ///
        /// These are asked first whenever a slot is let go, and would
        /// take every one from the requests that wait for a slot
        /// (`suspended_head`), the reads among them. So the two take
        /// turns: after a two-trip mutation was started past them, one
        /// slot is left for them until they had it (`suspended_owed`).
        /// One is left too for a stream's re-render that found none
        /// (`stream_owed`), which is otherwise tried only on a poll.
        fn waiting_may_start(server: *Server, conn: *const Connection) bool {
            assert(server.mutation_waiting_head == conn);
            if (server.mutation_cron_waits) return false;
            const idle = server.idle_slots_count();
            // Answered as overloaded, or it waits at the front.
            if (idle == 0) return server.all_sidecar_slots_stuck();
            if (server.mutation_queue.count == 0) return true;
            var needed: u32 = 1;
            if (conn.waiting_barrier) {
                const next = conn.active_next orelse return false;
                if (next.waiting_barrier) return false;
                needed += 1;
            }
            if (server.suspended_owed and server.suspended_head != null) needed += 1;
            if (server.stream_owed) needed += 1;
            return idle >= needed;
        }

        /// Give `slot` its operation's time and its place in the queue,
        /// the last. The slot has taken the clock's (`now_us`), and
        /// nothing has been given that yet: no query, no CALL, no phase
        /// that is given a time.
        pub fn join(server: *Server, slot: *PipelineSlot) void {
            assert(slot.kind != .none);
            // A re-render is a read.
            assert(slot.kind != .stream);
            assert(slot.call_number == 0);
            assert(slot.now_us > 0);
            const now_us = server.state_machine.mutation_issue();
            assert(now_us >= slot.now_us);
            if (server.mutation_queue.last()) |last| {
                assert(now_us > server.pipeline_slots[last].now_us);
            }
            slot.now_us = now_us;
            server.mutation_queue.push(server.slot_index(slot));
        }

        /// The same for a cron that writes, with the turn: it starts only
        /// with no mutation in flight, so it is the first.
        pub fn join_first(server: *Server, slot: *PipelineSlot) void {
            assert(server.mutation_queue.count == 0);
            join(server, slot);
            const taken = turn_take(server, slot);
            assert(taken);
        }

        /// A barrier with its place in the queue, and others before it:
        /// it waits in its slot, on no sidecar's channel, for none of it
        /// has run or been sent but a Zig handler's `route`.
        pub fn turn_wait(server: *Server, slot: *PipelineSlot) void {
            assert(slot.kind == .request);
            assert(slot.call_number == 0);
            assert(queued(server, slot));
            assert(!turn_held(server, slot));
            // Pair: who is let in behind others (`waiting_may_start`).
            assert(server.mutation_queue.count > 1);
            slot.channel = null;
            slot.stage = .mutation_wait;
            log.mark.debug("mutation turn: a barrier waits in slot={d}", .{
                server.slot_index(slot),
            });
        }

        /// It is the turn of a barrier that waited in its slot: read its
        /// rows and go on as one that found the queue empty.
        fn turn_given(server: *Server, slot: *PipelineSlot) void {
            assert(slot.stage == .mutation_wait);
            assert(slot.kind == .request);
            assert(!server.commit_dispatch_entered);
            const taken = turn_take(server, slot);
            assert(taken);
            // A Zig handler's `route` has run, and gave the message.
            if (slot.msg_set) {
                slot.stage = .prefetch;
                return server.commit_dispatch_resume(slot);
            }
            const conn = slot.connection.?;
            assert(conn.state == .ready);
            const channel = server.ready_channel() orelse {
                // Its sidecars went while it waited. Nothing was sent:
                // it waits for one as a request that comes now does.
                server.pipeline_reset(slot);
                return server.suspend_connection(conn);
            };
            const request = &conn.request.?;
            const route = Server.native_route(request.method, request.path).?;
            assert(route.operation == slot.sidecar.operation);
            slot.sidecar.operation = .root;
            slot.channel = channel;
            slot.pending_since = server.tick_count;
            slot.stage = .idle;
            server.first_call(slot, conn, &route, request);
        }

        /// The slot waits for the turn, between dispatches: its rows, or
        /// its declared queries, are next.
        pub fn turn_awaited(slot: *const PipelineSlot) bool {
            return slot.stage == .execute_route_prefetch or slot.stage == .mutation_wait;
        }

        /// The slot has a place in the queue: it was given a mutation's
        /// time, and its operation is not over.
        pub fn queued(server: *const Server, slot: *const PipelineSlot) bool {
            return server.mutation_queue.holds(server.slot_index(slot));
        }

        /// Give `slot` the turn, or false: another mutation has it, or
        /// one with an earlier time is still to come. A slot that has it
        /// already keeps it (a barrier rerouted to two round trips).
        pub fn turn_take(server: *Server, slot: *const PipelineSlot) bool {
            assert(server.handle_lock == null);
            const index = server.slot_index(slot);
            assert(server.mutation_queue.holds(index));
            if (server.mutation_queue.first().? != index) return false;
            // Pair: the turn is only ever the first one's (`invariants`).
            if (server.mutation_turn) |holder| assert(holder == index);
            server.mutation_turn = index;
            return true;
        }

        /// The slot has the turn.
        pub fn turn_held(server: *const Server, slot: *const PipelineSlot) bool {
            const holder = server.mutation_turn orelse return false;
            return holder == server.slot_index(slot);
        }

        /// Give back the slot's place in the queue, and the turn if it
        /// has it, when it has a place: its operation is over, committed
        /// or not, or it is a read after all. True: it had one, and the
        /// caller sees to it that the next is woken (`resume_waiting`, by
        /// `drain_after_dispatch` or `tick` when the slot is let go).
        pub fn leave(server: *Server, slot: *const PipelineSlot) bool {
            if (!queued(server, slot)) {
                assert(!turn_held(server, slot));
                return false;
            }
            if (turn_held(server, slot)) server.mutation_turn = null;
            server.mutation_queue.remove(server.slot_index(slot));
            assert(!turn_held(server, slot));
            return true;
        }

        /// Queue a connection whose request may write behind a barrier,
        /// or, a barrier itself, behind the mutations in flight. It holds
        /// no slot while it waits; `resume_waiting` dispatches it again,
        /// oldest first.
        pub fn wait(server: *Server, conn: *Connection, kind: Kind) void {
            assert(kind != .read);
            assert(conn.state == .ready);
            assert(conn.identity != null);
            // Dispatched from one queue or the other, or fresh: never
            // while it still waits.
            assert(conn.waiting == .none);
            assert(conn.active_next == null);
            conn.waiting = .mutation_turn;
            conn.waiting_barrier = kind == .barrier;
            switch (kind) {
                .read => unreachable,
                .barrier => log.mark.debug("mutation turn: connection waits fd={d}", .{conn.fd}),
                .two_trips => log.mark.debug(
                    "mutation turn: connection waits behind a barrier fd={d}",
                    .{conn.fd},
                ),
            }

            if (server.mutation_waiting_tail) |tail| {
                tail.active_next = conn;
            } else {
                server.mutation_waiting_head = conn;
            }
            server.mutation_waiting_tail = conn;
            // The first two-trip one behind a barrier may let it in.
            if (kind == .two_trips) {
                const head = server.mutation_waiting_head.?;
                if (head.active_next == conn) waiting_start(server);
            }
        }

        /// Move the queue along after a mutation left it: the first in it
        /// takes the turn if it waited for that, then what may be given a
        /// time now is started: an operation submitted for a worker's
        /// run, a cron that is due, then the connections that wait, in
        /// order.
        ///
        /// Submitted operations and crons are otherwise looked for only
        /// on a poll, and the queue may never be seen empty on one, so
        /// they are started before the connections, or they would wait
        /// for as long as requests keep coming. Submitted operations and
        /// connections take turns (`Workers.submitted_held`).
        pub fn resume_waiting(server: *Server) void {
            assert(!server.commit_dispatch_entered);
            assert((server.mutation_waiting_head == null) ==
                (server.mutation_waiting_tail == null));
            turn_give(server);
            if (server.sidecar_bus_wired) {
                Workers.submitted_start(server);
                Workers.cron_try_start(server);
            }
            waiting_start(server);
        }

        /// Start the connections that wait, oldest first, for as long as
        /// the first may.
        fn waiting_start(server: *Server) void {
            // Bounded: each pass takes a request off the queue, and one
            // that was first is not put back (`dispatch_request`). Those
            // behind it are at most a whole receive buffer of each
            // connection.
            for (0..Server.drain_passes_max) |_| {
                const conn = server.mutation_waiting_head orelse return;
                if (!waiting_may_start(server, conn)) return;
                server.mutation_waiting_head = conn.active_next;
                if (server.mutation_waiting_head == null) server.mutation_waiting_tail = null;
                conn.active_next = null;
                assert(conn.waiting == .mutation_turn);
                conn.waiting = .none;
                server.mutation_waiting_owed = false;
                if (!conn.waiting_barrier) server.suspended_owed = server.suspended_head != null;
                // Nothing closes a connection that waits with a
                // complete request: it is neither reading nor sending.
                assert(conn.state == .ready);
                server.dispatch_request(conn, .waited);
            } else unreachable;
        }

        /// While the first in the queue waits for the turn and nobody has
        /// it, resume that slot. Each pass sends its CALL, or lets it go
        /// and looks at the next one (a Zig handler's ends in the pass).
        fn turn_give(server: *Server) void {
            for (0..server.pipeline_slots.len + 1) |_| {
                if (server.mutation_turn != null) return;
                const first = server.mutation_queue.first() orelse return;
                const slot = &server.pipeline_slots[first];
                switch (slot.stage) {
                    .execute_route_prefetch => {
                        assert(slot.sidecar.is_mutation);
                        server.commit_dispatch_resume(slot);
                    },
                    .mutation_wait => turn_given(server, slot),
                    // Its first CALL is out: its RESULT takes the turn.
                    else => return,
                }
            } else unreachable;
        }

        /// The queue, the turn and the slots agree. Between dispatches.
        pub fn invariants(server: *const Server) void {
            comptime assert(constants.verify);
            const queue = &server.mutation_queue;
            var before_us = server.state_machine.mutation_committed_us;
            assert(@popCount(queue.members) == queue.count);
            for (queue.slots[0..queue.count]) |index| {
                assert(queue.holds(index));
                const slot = &server.pipeline_slots[index];
                assert(slot.stage != .idle);
                assert(slot.kind != .stream);
                assert(slot.now_us > before_us);
                before_us = slot.now_us;
            }
            assert(before_us <= server.state_machine.mutation_issued_us);
            if (server.mutation_turn) |holder| assert(queue.first().? == holder);
            for (server.pipeline_slots, 0..) |*slot, index| {
                if (slot.stage == .mutation_wait) {
                    assert(queue.holds(@intCast(index)));
                    assert(server.mutation_turn != @as(?u8, @intCast(index)));
                    assert(slot.channel == null);
                    assert(slot.call_number == 0);
                }
                if (!slot.sidecar.is_mutation) continue;
                assert(queue.holds(@intCast(index)));
                switch (slot.stage) {
                    .handle_pending, .execute_writes => {
                        assert(server.mutation_turn.? == index);
                    },
                    else => {},
                }
            }
        }

        /// After what can move the queue along has run: the first in it
        /// does not wait for a turn that nobody has.
        pub fn turn_check(server: *const Server) void {
            comptime assert(constants.verify);
            if (server.mutation_turn != null) return;
            const first = server.mutation_queue.first() orelse return;
            assert(!turn_awaited(&server.pipeline_slots[first]));
        }
    };
}

test "mutation queue: the order they joined in, whoever leaves" {
    var queue: MutationQueueType(4) = .{};
    try std.testing.expectEqual(@as(?u8, null), queue.first());
    for ([_]u8{ 2, 0, 3, 1 }) |slot| {
        try std.testing.expect(!queue.holds(slot));
        queue.push(slot);
        try std.testing.expect(queue.holds(slot));
    }
    try std.testing.expectEqual(@as(?u8, 2), queue.first());
    try std.testing.expectEqual(@as(?u8, 1), queue.last());
    // From the middle, the front, and the end.
    queue.remove(3);
    try std.testing.expectEqualSlices(u8, &.{ 2, 0, 1 }, queue.slots[0..queue.count]);
    try std.testing.expect(!queue.holds(3));
    for ([_]u8{ 2, 0, 1 }) |slot| try std.testing.expect(queue.holds(slot));
    queue.remove(2);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, queue.slots[0..queue.count]);
    queue.push(3);
    queue.remove(3);
    queue.remove(0);
    queue.remove(1);
    try std.testing.expectEqual(@as(u8, 0), queue.count);
    try std.testing.expect(!queue.holds(1));
}
