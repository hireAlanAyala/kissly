//! The first control byte (under 0x20, or DEL) of some bytes, a block at
//! a time.
//!
//! Every byte of a page and of a request header's value is checked for
//! one, and almost none is found: whole blocks are looked at first, and
//! the bytes one by one only in the block that holds one and in what is
//! left past the last whole block. So the place found is the first's, and
//! what is refused, and where, is what a walk over the bytes says.

const std = @import("std");
const assert = std.debug.assert;

/// 32 bytes: one register of the CPUs a server runs on (AVX2), or two of
/// the smallest (SSE2, NEON). Wider would leave more of a header's value,
/// often 20 to 100 bytes, to the walk.
const block_size = 32;

/// Where a caller's rule differs from "no control byte".
pub const Set = struct {
    /// Control bytes that are allowed.
    allowed: []const u8,
    /// Bytes refused though they are no control bytes.
    refused: []const u8 = "",
};

/// Markup: a tab, a line feed and a carriage return are its only control
/// bytes. The server holds an answer's items to it (sidecar_answer.zig),
/// and the TypeScript SDK the call that wrote them
/// (packages/ts/native/markup.zig).
pub const markup: Set = .{ .allowed = "\t\n\r" };

/// The index of the first byte of `bytes` that `set` refuses, or null.
pub fn find(bytes: []const u8, comptime set: Set) ?usize {
    var start: usize = 0;
    while (bytes.len - start >= block_size) : (start += block_size) {
        const block: @Vector(block_size, u8) = bytes[start..][0..block_size].*;
        if (@reduce(.Or, refuses(block_size, block, set)) != 0) break;
    }
    assert(start <= bytes.len);
    for (bytes[start..], start..) |byte, index| {
        if (refuses(1, .{byte}, set)[0] != 0) return index;
    }
    return null;
}

/// For each byte whether it is refused: one rule, for a block and for a
/// single byte.
inline fn refuses(
    comptime size: u32,
    bytes: @Vector(size, u8),
    comptime set: Set,
) @Vector(size, u1) {
    const Bytes = @Vector(size, u8);
    var refused = @intFromBool(bytes < @as(Bytes, @splat(0x20))) |
        @intFromBool(bytes == @as(Bytes, @splat(0x7f)));
    inline for (set.allowed) |byte| {
        comptime assert(byte < 0x20 or byte == 0x7f);
        refused &= @intFromBool(bytes != @as(Bytes, @splat(byte)));
    }
    inline for (set.refused) |byte| {
        comptime assert(byte >= 0x20 and byte != 0x7f);
        refused |= @intFromBool(bytes == @as(Bytes, @splat(byte)));
    }
    return refused;
}

/// The rule as a walk over the bytes, for the tests to compare with.
fn find_by_walk(bytes: []const u8, set: Set) ?usize {
    for (bytes, 0..) |byte, index| {
        const control = byte < 0x20 or byte == 0x7f;
        if (control and std.mem.indexOfScalar(u8, set.allowed, byte) == null) return index;
        if (std.mem.indexOfScalar(u8, set.refused, byte) != null) return index;
    }
    return null;
}

const sets_tested = [_]Set{
    .{ .allowed = "" },
    .{ .allowed = "\t" },
    .{ .allowed = "\t\n\r" },
    .{ .allowed = "", .refused = "<" },
};

test "find: every byte value at every place, at each length round one and two blocks" {
    inline for (sets_tested) |set| {
        for (0..2 * block_size + 2) |len| {
            var buffer: [2 * block_size + 2]u8 = @splat('a');
            const bytes = buffer[0..len];
            try std.testing.expectEqual(null, find(bytes, set));
            for (0..len) |place| for (0..256) |value| {
                bytes[place] = @intCast(value);
                try std.testing.expectEqual(find_by_walk(bytes, set), find(bytes, set));
                bytes[place] = 'a';
            };
        }
    }
}

test "find: the first of several" {
    var prng = @import("stdx").PRNG.from_seed_testing();
    for (0..10_000) |_| {
        var buffer: [3 * block_size]u8 = @splat('a');
        const bytes = buffer[0..prng.int_inclusive(usize, buffer.len)];
        if (bytes.len > 0) {
            for (0..prng.int_inclusive(usize, 4)) |_| bytes[prng.index(bytes)] = prng.int(u8);
        }
        inline for (sets_tested) |set| {
            try std.testing.expectEqual(find_by_walk(bytes, set), find(bytes, set));
        }
    }
}
