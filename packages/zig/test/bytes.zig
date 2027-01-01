//! CALLs written by hand, and RESULTs read back, for the adapter's tests.
//! A CALL's bytes are put together here from the protocol's document, a
//! field at a time, and a RESULT is taken apart with the server's readers.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const protocol = @import("protocol");
const stdx = @import("stdx");
const adapter = @import("adapter");

const wire = protocol.wire;

pub const Adapter = adapter.AdapterType(@import("actions").actions);

pub const visitor = 0x212223242526272829_2a2b2c2d2e2f30;
pub const user = 0xbeef;
pub const id = 0x0102030405060708_090a0b0c0d0e0f10;
pub const id_text = "0102030405060708090a0b0c0d0e0f10";
pub const now_us = 1_765_000_000_123_456;
pub const seed: [32]u8 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`".*;

/// Bytes written in order.
pub const Bytes = struct {
    buffer: [wire.frame_max]u8 = undefined,
    used: usize = 0,

    pub fn slice(bytes: *const Bytes) []const u8 {
        return bytes.buffer[0..bytes.used];
    }

    pub fn raw(bytes: *Bytes, given: []const u8) void {
        stdx.copy_disjoint(.exact, u8, bytes.buffer[bytes.used..][0..given.len], given);
        bytes.used += given.len;
    }

    pub fn int(bytes: *Bytes, comptime Int: type, value: Int, endian: std.builtin.Endian) void {
        var encoded: [@divExact(@bitSizeOf(Int), 8)]u8 = undefined;
        std.mem.writeInt(Int, &encoded, value, endian);
        bytes.raw(&encoded);
    }

    /// `[len: u16 BE][bytes]`.
    pub fn sized(bytes: *Bytes, given: []const u8) void {
        bytes.int(u16, @intCast(given.len), .big);
        bytes.raw(given);
    }

    /// The operation's context: 92 bytes, of a request.
    pub fn context(bytes: *Bytes, given_user: u128) void {
        bytes.context_of(visitor, given_user);
    }

    pub fn context_of(bytes: *Bytes, given_visitor: u128, given_user: u128) void {
        bytes.int(u64, now_us, .big);
        bytes.int(u128, given_visitor, .little);
        bytes.int(u128, given_user, .little);
        bytes.raw(&seed);
        bytes.int(u128, 0, .little);
        bytes.int(u32, 0, .big);
    }

    pub fn route_prefetch(
        bytes: *Bytes,
        given_user: u128,
        method: u8,
        path: []const u8,
        body: []const u8,
    ) void {
        bytes.context(given_user);
        bytes.raw(&.{method});
        bytes.sized(path);
        bytes.sized(body);
    }

    /// A second trip's args before its row sets.
    pub fn handle_render(
        bytes: *Bytes,
        given_user: u128,
        operation: u16,
        given_id: u128,
        body: []const u8,
    ) void {
        bytes.context(given_user);
        bytes.int(u16, operation, .big);
        bytes.int(u128, given_id, .little);
        bytes.sized(""); // No route section.
        bytes.sized(""); // No parameters.
        bytes.sized(body);
        bytes.sized(""); // No packed files.
    }

    /// The args of a request of one trip before its row sets.
    pub fn one_trip(
        bytes: *Bytes,
        given_user: u128,
        operation: u16,
        method: u8,
        path: []const u8,
        params: []const u8,
        body: []const u8,
    ) void {
        bytes.context(given_user);
        bytes.int(u16, operation, .big);
        bytes.int(u128, 0, .little);
        bytes.int(u16, @intCast(1 + path.len), .big);
        bytes.raw(&.{method});
        bytes.raw(path);
        bytes.sized(params);
        bytes.sized(body);
        bytes.sized(""); // No packed files.
    }

    /// A row set's columns and the number of its rows.
    pub fn rows(bytes: *Bytes, columns: []const []const u8, count: u32) void {
        bytes.int(u16, @intCast(columns.len), .big);
        for (columns) |column| bytes.sized(column);
        bytes.int(u32, count, .big);
    }

    pub fn cell(bytes: *Bytes, value: wire.Value) void {
        switch (value) {
            .integer => |integer| {
                bytes.raw(&.{1});
                bytes.int(i64, integer, .little);
            },
            .float => |float| {
                bytes.raw(&.{2});
                bytes.int(u64, @bitCast(float), .little);
            },
            .text => |text| {
                bytes.raw(&.{3});
                bytes.sized(text);
            },
            .blob => |blob| {
                bytes.raw(&.{4});
                bytes.sized(blob);
            },
            .null => bytes.raw(&.{5}),
        }
    }
};

/// The adapter's answers go here: not zeros before a CALL, so that a byte
/// it did not write is seen.
var out: [wire.frame_max]u8 = @splat(0xa5);

pub const request_id = 0x1122334455667788;

/// Answer a CALL: its flag and its data, taken apart by the server.
pub fn answer(call: []const u8, args: []const u8) !wire.ResultPayload {
    const bytes = Adapter.answer(call, request_id, args, &out);
    // Nothing of a CALL stays when it is answered.
    try testing.expect(adapter.memory.untouched());
    const frame = wire.parse_sidecar_frame(bytes) orelse return error.TestNoFrame;
    try testing.expectEqual(wire.CallTag.result, frame.tag);
    try testing.expectEqual(@as(u64, request_id), frame.request_id);
    return wire.parse_result_payload(frame.payload) orelse error.TestNoPayload;
}

/// Hold a CALL to a failure of `class` whose text is `text`, whole.
pub fn failure_expect(
    call: []const u8,
    args: []const u8,
    class: wire.FailureClass,
    text: []const u8,
) !void {
    const result = try answer(call, args);
    try testing.expectEqual(wire.ResultFlag.failure, result.flag);
    const failure = wire.parse_failure(result.data) orelse return error.TestNoFailure;
    try testing.expectEqualStrings(text, failure.text);
    try testing.expectEqual(class, failure.class);
    try testing.expectEqualStrings("", failure.place);
}

/// Takes bytes apart in order.
pub const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,

    pub fn take(reader: *Reader, size: usize) []const u8 {
        assert(reader.bytes.len - reader.pos >= size);
        defer reader.pos += size;

        return reader.bytes[reader.pos..][0..size];
    }

    pub fn int(reader: *Reader, comptime Int: type, endian: std.builtin.Endian) Int {
        const size = @divExact(@bitSizeOf(Int), 8);
        return std.mem.readInt(Int, reader.take(size)[0..size], endian);
    }

    pub fn sized(reader: *Reader) []const u8 {
        return reader.take(reader.int(u16, .big));
    }

    /// A statement: its SQL and its parameters, as the server reads them.
    pub fn statement_expect(
        reader: *Reader,
        sql: []const u8,
        parameters: []const wire.Value,
    ) !void {
        try testing.expectEqualStrings(sql, reader.sized());
        try testing.expectEqual(parameters.len, reader.int(u8, .big));
        for (parameters) |parameter| {
            const read = wire.read_value(reader.bytes, reader.pos) orelse
                return error.TestNoValue;
            reader.pos = read.pos;
            try value_expect(parameter, read.value);
        }
    }

    pub fn end_expect(reader: *const Reader) !void {
        try testing.expectEqual(reader.bytes.len, reader.pos);
    }
};

pub fn value_expect(expected: wire.Value, actual: wire.Value) !void {
    switch (expected) {
        .text => |text| {
            try testing.expect(actual == .text);
            try testing.expectEqualStrings(text, actual.text);
        },
        .blob => |blob| {
            try testing.expect(actual == .blob);
            try testing.expectEqualSlices(u8, blob, actual.blob);
        },
        else => try testing.expectEqual(expected, actual),
    }
}

/// What a handle's answer says, apart from its writes and pieces.
pub const Said = struct {
    status: []const u8,
    session: wire.SessionByte = .none,
    user: u128 = 0,
    keep: bool = false,
    writes: u8 = 0,
};

/// Read a handle's answer up to its writes, which the reader is left at.
pub fn said_expect(reader: *Reader, said: Said) !void {
    try testing.expectEqualStrings(said.status, reader.sized());
    try testing.expectEqual(@intFromEnum(said.session), reader.int(u8, .big));
    if (said.session.names_user()) {
        try testing.expectEqual(said.user, reader.int(u128, .little));
    }
    try testing.expectEqual(@intFromBool(said.keep), reader.int(u8, .big));
    try testing.expectEqual(said.writes, reader.int(u8, .big));
    for (0..said.writes) |_| {
        try testing.expectEqual(0, reader.int(u8, .big)); // RowsKind.unstated
        try testing.expectEqual(0, reader.int(u32, .big));
    }
}

/// The rest of a handle's answer: no dispatch, no deletion, and `pieces`.
pub fn pieces_expect(
    reader: *Reader,
    pieces: []const struct { wire.ItemKind, []const u8 },
) !void {
    try testing.expectEqual(0, reader.int(u8, .big)); // dispatches
    try testing.expectEqual(0, reader.int(u8, .big)); // deletions
    try testing.expectEqual(pieces.len, reader.int(u8, .big));
    for (pieces) |piece| {
        const kind, const text = piece;
        try testing.expectEqual(@intFromEnum(kind), reader.int(u8, .big));
        try testing.expectEqualStrings(text, reader.take(reader.int(u32, .big)));
    }
    try reader.end_expect();
}
