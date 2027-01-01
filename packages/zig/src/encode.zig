//! What the adapter writes: the READY and the RESULT, in bytes of its
//! own making (docs/internal/sidecar-protocol.md, "Frame Types"). The
//! server's writers are not used, and the vectors say whether these agree
//! with it (`packages/vectors/frames.json`).

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol");

const memory = @import("memory.zig");

const wire = protocol.wire;

/// The bytes of a RESULT, written in order. What does not fit refuses
/// the CALL (`memory.refuse`), and nothing more is written.
pub const Frame = struct {
    buffer: *[wire.frame_max]u8,
    used: u32 = 0,

    pub fn raw(frame: *Frame, bytes: []const u8) void {
        if (memory.refused() != null) return;
        if (bytes.len > frame.buffer.len - frame.used) {
            return memory.refuse(.limit, "the answer, its writes and its page together, is " ++
                "more than the {d} bytes a frame holds (frame_max)", .{frame.buffer.len});
        }
        stdx.copy_disjoint(.exact, u8, frame.buffer[frame.used..][0..bytes.len], bytes);
        frame.used += @intCast(bytes.len);
    }

    pub fn byte(frame: *Frame, value: u8) void {
        frame.raw(&.{value});
    }

    /// Big-endian, as every length and number of a frame but an id.
    pub fn int(frame: *Frame, comptime Int: type, value: Int) void {
        var bytes: [@divExact(@bitSizeOf(Int), 8)]u8 = undefined;
        std.mem.writeInt(Int, &bytes, value, .big);
        frame.raw(&bytes);
    }

    /// An id where the layout has one: 16 bytes, little-endian.
    pub fn id(frame: *Frame, value: u128) void {
        var bytes: [16]u8 = undefined;
        std.mem.writeInt(u128, &bytes, value, .little);
        frame.raw(&bytes);
    }
};

/// `[tag 0x11][request_id: u64 BE][flag: u8]`, before the data.
pub fn result_begin(frame: *Frame, request_id: u64, flag: wire.ResultFlag) void {
    assert(frame.used == 0);
    frame.byte(@intFromEnum(wire.CallTag.result));
    frame.int(u64, request_id);
    frame.byte(@intFromEnum(flag));
    assert(frame.used == wire.result_prefix_size);
}

/// `[class: u8][place_len: u16 BE][place][text_len: u16 BE][text]`.
pub fn failure(frame: *Frame, class: wire.FailureClass, place: []const u8, text: []const u8) void {
    assert(place.len <= wire.failure_place_max);
    assert(text.len > 0);
    assert(text.len <= wire.failure_text_max);
    frame.byte(@intFromEnum(class));
    frame.int(u16, @intCast(place.len));
    frame.raw(place);
    frame.int(u16, @intCast(text.len));
    frame.raw(text);
}

/// `[decline: u8][operation: u16 BE][id_len: u16 BE][id]`: which route
/// turned the request away, or zero when no route is for it, and the id
/// it gave when that is none. `returned_nothing` is written like the
/// others and is no Zig route's: one with a path that returns nothing does
/// not compile.
pub fn route_declined(frame: *Frame, declined: wire.RouteDeclined) void {
    assert((declined.operation == 0) == (declined.decline == .no_match));
    assert((declined.text.len > 0) == (declined.decline == .id_malformed));
    assert(declined.text.len <= wire.declined_id_max);
    frame.byte(@intFromEnum(declined.decline));
    frame.int(u16, declined.operation);
    frame.int(u16, @intCast(declined.text.len));
    frame.raw(declined.text);
}

/// A route's answer before its declarations:
/// `[operation: u16 BE][id: 16 LE][body_len: u16 BE][body]`.
pub fn route_result(frame: *Frame, operation: u16, id: u128, data: []const u8) void {
    assert(operation > 0);
    frame.int(u16, operation);
    frame.id(id);
    frame.int(u16, @intCast(data.len));
    frame.raw(data);
}

/// One read declared: its mode, then its statement as it was encoded.
pub fn declaration(frame: *Frame, mode: wire.QueryMode, statement: []const u8) void {
    assert(statement.len > 0);
    frame.byte(@intFromEnum(mode));
    frame.raw(statement);
}

/// The name of a read: `[key_len: u8][key][mode: u8]`.
pub fn key(frame: *Frame, name: []const u8, mode: wire.QueryMode) void {
    frame.byte(@intCast(name.len));
    frame.raw(name);
    frame.byte(@intFromEnum(mode));
}

/// The rows a write says it changes: the server compares them with those
/// SQLite changed, and saves nothing when they differ.
pub const RowsExpected = struct { kind: wire.RowsKind = .unstated, count: u32 = 0 };

/// One write: its statement as it was encoded, and its rows.
pub const Write = struct { statement: []const u8, rows: RowsExpected = .{} };

/// What a handle answered. The writes and the pieces are encoded.
pub const Answer = struct {
    status: []const u8,
    session: wire.SessionByte = .none,
    /// The user signed in or revoked; zero when the session byte names none.
    user: u128 = 0,
    /// A refusal's writes are saved.
    keep: bool = false,
    writes: []const Write = &.{},
    pieces_count: u8 = 0,
    pieces: []const u8 = "",
    /// The workers it dispatched, each encoded (`worker.zig`).
    dispatches_count: u8 = 0,
    dispatches: []const u8 = "",
    /// The files it deletes, `[name_len: u8][name]` each (`packs.zig`).
    deletes_count: u8 = 0,
    deletes: []const u8 = "",
};

/// A handle's answer whole:
///
///     [status_len: u16 BE][status][session: u8][user: 16 LE, a sign-in's]
///     [keep: u8][write_count: u8][rows: write_count x (kind: u8, count: u32 BE)]
///     [writes][dispatch_count: u8][dispatches][delete_count: u8][deletes]
///     [item_count: u8][items]
pub fn handle_answer(frame: *Frame, answer: Answer) void {
    assert(answer.status.len > 0);
    assert(answer.writes.len <= wire.writes_max);
    assert(answer.pieces_count <= wire.items_max);
    assert((answer.user != 0) == answer.session.names_user());
    frame.int(u16, @intCast(answer.status.len));
    frame.raw(answer.status);
    frame.byte(@intFromEnum(answer.session));
    if (answer.session.names_user()) frame.id(answer.user);
    frame.byte(@intFromBool(answer.keep));
    frame.byte(@intCast(answer.writes.len));
    for (answer.writes) |write| {
        if (write.rows.kind != .exactly) assert(write.rows.count == 0);
        frame.byte(@intFromEnum(write.rows.kind));
        frame.int(u32, write.rows.count);
    }
    for (answer.writes) |write| frame.raw(write.statement);
    assert(answer.dispatches_count <= wire.dispatches_per_handle_max);
    assert((answer.dispatches_count == 0) == (answer.dispatches.len == 0));
    frame.byte(answer.dispatches_count);
    frame.raw(answer.dispatches);
    assert((answer.deletes_count == 0) == (answer.deletes.len == 0));
    frame.byte(answer.deletes_count);
    frame.raw(answer.deletes);
    frame.byte(answer.pieces_count);
    frame.raw(answer.pieces);
}

/// What a process says of itself before its first CALL.
pub const Ready = struct {
    registry_checksum: u32,
    process: u64,
    handlers_fingerprint: u128,
    build_digest: u128,
    role: wire.ProcessRole,
};

/// `[tag 0x20][version: u16 BE][registry_checksum: u32 BE][process: u64
/// BE][fingerprint: u128 BE][build_digest: u128 BE][role: u8]`.
pub fn ready(buffer: *[wire.ready_frame_size]u8, said: Ready) void {
    assert(said.process > 0);
    buffer[0] = @intFromEnum(wire.CallTag.ready);
    std.mem.writeInt(u16, buffer[1..3], wire.protocol_version, .big);
    std.mem.writeInt(u32, buffer[3..7], said.registry_checksum, .big);
    std.mem.writeInt(u64, buffer[7..15], said.process, .big);
    std.mem.writeInt(u128, buffer[15..31], said.handlers_fingerprint, .big);
    std.mem.writeInt(u128, buffer[31..47], said.build_digest, .big);
    buffer[47] = @intFromEnum(said.role);
}
