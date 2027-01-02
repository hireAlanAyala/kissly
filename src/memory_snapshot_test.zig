//! What the TypeScript example's server holds in memory, in bytes, as a
//! snapshot: what one slot costs, what one connection costs, and the
//! whole. All of it follows from limits (each line names its own), and
//! all of it is allocated when the server starts.
//!
//! A limit raised, or a field added, fails this test until the numbers
//! are updated, so the commit that does it shows what it costs:
//!
//!     SNAP_UPDATE=1 ./zig/zig build test-sidecar
//!
//! Read the numbers in the diff before committing them. The types are
//! the real server's (its IO, its options, `build_sidecar_sim` in
//! build.zig), not the simulation's, which has two slots and simulated
//! IO.
//!
//! Not here: what SQLite, node and the kernel take, and whether the
//! memory is ever touched (docs/internal/decision-bounded-work.md).

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const IO = @import("dte/io.zig").IO;
const constants = @import("dte/constants.zig");
const protocol = @import("dte/protocol.zig");
const http = @import("dte/http.zig");
const pd = @import("dte/pending_dispatch.zig");
const handle_render = @import("dte/sidecar_dispatch.zig").HandleRender.of(project_names.body_max);
const project_names = @import("project_names.zig");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const dte = @import("dte.zig");

comptime {
    // Run here too, with the example's own project in production's mode.
    _ = @import("tables_linked_test.zig");
}

const Server = @import("dte/server.zig").ServerType(App, IO, App.Storage);
const Slot = Server.PipelineSlot;
const Connection = std.meta.Child(@FieldType(Server, "connections"));
const ShmBus = @FieldType(Server, "shm_bus");
const SidecarBus = @FieldType(Server, "sidecar_bus");
const WorkerDispatch = @FieldType(Server, "worker_dispatch");
const ResponsePool = @FieldType(Server, "response_pool");

const Snap = stdx.Snap;
const snap = Snap.snap_fn("src");

/// The memory of one slot: its struct, its large buffers, its place in
/// the shared memory, and the server's own copy of its answer.
const slot_bytes = @sizeOf(Slot) + message_bytes + @sizeOf(Slot.Memory) + @sizeOf(ShmBus.SlotPair) +
    protocol.frame_max;

const message_bytes = App.Message.size_of(project_names.body_max);

/// Its struct, and the receive buffer beside it.
const connection_bytes = @sizeOf(Connection) +
    http.recv_buf_size(project_names.compiled.request_body_max);
const connections_bytes = @as(u64, constants.connections_max) * connection_bytes;
const workers_bytes = @sizeOf(WorkerDispatch.Region) + protocol.frame_max;
const response_pool_bytes = @as(u64, ResponsePool.count) * @sizeOf(ResponsePool.Buffer);

/// The messages of the control socket's connections: one for each
/// sidecar process, of requests and of workers.
const sidecar_message_bytes = @sizeOf(std.meta.Elem(@FieldType(
    @FieldType(SidecarBus, "pool"),
    "buffers",
)));
const sidecar_messages_bytes = @as(u64, SidecarBus.messages_max) * sidecar_message_bytes;

/// The project's operations, as the compiler counts them: a server asks its
/// tables when it starts.
const OperationsNamed = @import("dte/project.zig").EnumOperationsType(@import("project").Operation);

/// How many dispatches the example's index has room for: as many for
/// each of its workers.
const pending_entries: u64 = pd.entries_max(OperationsNamed);
const workers: u64 = @divExact(pending_entries, constants.worker_dispatches_max);
const pending_bytes = @sizeOf(App.Wal.PendingIndex) + pending_entries * @sizeOf(pd.PendingDispatch);

fn total_bytes(slots: u64) u64 {
    assert(slots >= 1);
    return @sizeOf(Server) + pending_bytes + connections_bytes + workers_bytes +
        response_pool_bytes +
        sidecar_messages_bytes + handle_render.rows_max() +
        @offsetOf(ShmBus.Region, "slots") + slots * slot_bytes;
}

test "memory snapshot" {
    const large = http.response_large_max;
    var text: [4096]u8 = undefined;
    var stream = std.io.fixedBufferStream(&text);
    const lines = [_]struct { []const u8, u64, []const u8 }{
        .{ "a slot", slot_bytes, "" },
        .{ "  its struct, written for every request", @sizeOf(Slot), "slot_size_max" },
        .{ "  its message", message_bytes, "body_max" },
        .{ "  its declarations", protocol.declarations_max, "declarations_max" },
        .{ "  its handle answer", answer_max, "frame_max" },
        .{ "  its shared memory, both ways", @sizeOf(ShmBus.SlotPair), "frame_max" },
        .{ "  the copy of its answer", protocol.frame_max, "frame_max" },
        .{ "a connection", connection_bytes, "request_body_max, send_buf_max" },
        .{ "a large response buffer", large, "response_large_max" },
        .{ "a message of the control socket", sidecar_message_bytes, "frame_max" },
        .{ "the server's struct", @sizeOf(Server), "wal entry_max" },
        .{ "the dispatches not resolved", pending_bytes, "worker_dispatches_max" },
        .{ "  of each worker", pending_bytes / workers, "worker_dispatches_max" },
        .{ "the connections", connections_bytes, "connections_max" },
        .{ "the large response buffers", response_pool_bytes, "response_large_buffers_max" },
        .{ "the control socket", sidecar_messages_bytes, "sidecar_count, worker_processes_max" },
        .{ "the workers' shared memory", workers_bytes, "worker_processes_max, frame_max" },
        .{ "the rows of the CALL being built", handle_render.rows_max(), "frame_max" },
        .{ "in all, 4 slots", total_bytes(4), "pipeline_slots_max" },
        .{ "in all, 8 slots", total_bytes(8), "pipeline_slots_max" },
        .{ "in all, 32 slots", total_bytes(32), "pipeline_slots_max" },
    };
    for (lines) |line| {
        const name, const bytes, const limit = line;
        try stream.writer().print("{d: >10} {s}", .{ bytes, name });
        if (limit.len > 0) try stream.writer().print(" ({s})", .{limit});
        try stream.writer().writeByte('\n');
    }
    try snap(@src(),
        \\   1255862 a slot
        \\       992   its struct, written for every request (slot_size_max)
        \\      9696   its message (body_max)
        \\    131072   its declarations (declarations_max)
        \\    262134   its handle answer (frame_max)
        \\    589824   its shared memory, both ways (frame_max)
        \\    262144   the copy of its answer (frame_max)
        \\     83040 a connection (request_body_max, send_buf_max)
        \\    131072 a large response buffer (response_large_max)
        \\    262152 a message of the control socket (frame_max)
        \\    671456 the server's struct (wal entry_max)
        \\    807960 the dispatches not resolved (worker_dispatches_max)
        \\    269320   of each worker (worker_dispatches_max)
        \\  10629120 the connections (connections_max)
        \\   1048576 the large response buffers (response_large_buffers_max)
        \\  13631904 the control socket (sidecar_count, worker_processes_max)
        \\   9764864 the workers' shared memory (worker_processes_max, frame_max)
        \\    242276 the rows of the CALL being built (frame_max)
        \\  41885140 in all, 4 slots (pipeline_slots_max)
        \\  46908588 in all, 8 slots (pipeline_slots_max)
        \\  77049276 in all, 32 slots (pipeline_slots_max)
        \\
    ).diff(stream.getWritten());
}

const answer_max = @sizeOf(@FieldType(Slot.Memory, "handle"));

comptime {
    // The options of the server a project gets (`build_project.zig`), so
    // that the second of the totals is what one holds.
    assert(constants.pipeline_slots_max == 8);
    // The parts said are the whole of a slot's memory.
    assert(@sizeOf(Slot.Memory) - (protocol.declarations_max + answer_max) <
        @max(@alignOf(Slot.Memory), 2));
}
