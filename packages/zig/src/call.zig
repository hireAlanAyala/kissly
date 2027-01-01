//! A CALL's args, taken apart in the order the protocol's page gives them
//! (docs/internal/sidecar-protocol.md). What is read here is not judged
//! here: `adapter.zig` says what a CALL of these parts is refused for.

const std = @import("std");
const assert = std.debug.assert;

const memory = @import("memory.zig");

/// `[method: u8][path_len: u16 BE][path][body_len: u16 BE][body]`.
pub const RoutePrefetch = struct {
    method: u8,
    /// The path and the query.
    target: []const u8,
    body: []const u8,

    pub fn read(taker: *Taker) RoutePrefetch {
        // In the order of the bytes: a literal's fields are read in order.
        return .{ .method = taker.take(1)[0], .target = taker.sized(), .body = taker.sized() };
    }
};

/// `[operation: u16 BE][id: 16 LE][route_len: u16 BE][method: u8,
/// path][params_len: u16 BE][params][body_len: u16 BE][body]
/// [packs_len: u16 BE][packs]`, before the row sets.
pub const HandleRender = struct {
    operation: u16,
    /// Zero for none.
    id: u128,
    /// The method and the target of a request of one trip; else empty.
    route: []const u8,
    /// What the server gave the reads of a request of one trip.
    params: []const u8,
    body: []const u8,
    packs: []const u8,

    pub fn read(taker: *Taker) HandleRender {
        return .{
            .operation = std.mem.readInt(u16, taker.take(2)[0..2], .big),
            .id = std.mem.readInt(u128, taker.take(16)[0..16], .little),
            .route = taker.sized(),
            .params = taker.sized(),
            .body = taker.sized(),
            .packs = taker.sized(),
        };
    }
};

/// `[operation: u16 BE][id: 16 LE][body_len: u16 BE][body]`: the first
/// trip of an action the server submits, for a worker's run or a cron's.
pub const SubmittedPrefetch = struct {
    operation: u16,
    id: u128,
    body: []const u8,

    pub fn read(taker: *Taker) SubmittedPrefetch {
        return .{
            .operation = std.mem.readInt(u16, taker.take(2)[0..2], .big),
            .id = std.mem.readInt(u128, taker.take(16)[0..16], .little),
            .body = taker.sized(),
        };
    }
};

/// Takes a CALL's args apart, in order. Past their end it gives zeros and
/// remembers it, and the caller refuses the CALL once.
pub const Taker = struct {
    bytes: []const u8,
    pos: usize,
    short: bool = false,

    /// The longest `take` of a fixed size: an id's.
    const zeros: [16]u8 = @splat(0);

    pub fn take(taker: *Taker, comptime size: usize) []const u8 {
        comptime assert(size <= zeros.len);
        assert(taker.pos <= taker.bytes.len);
        if (taker.short or taker.bytes.len - taker.pos < size) {
            taker.short = true;
            return zeros[0..size];
        }
        const taken = taker.bytes[taker.pos..][0..size];
        taker.pos += size;
        return taken;
    }

    /// `[len: u16 BE][bytes]`.
    pub fn sized(taker: *Taker) []const u8 {
        const size = std.mem.readInt(u16, taker.take(2)[0..2], .big);
        if (taker.short or taker.bytes.len - taker.pos < size) {
            taker.short = true;
            return "";
        }
        const taken = taker.bytes[taker.pos..][0..size];
        taker.pos += size;
        return taken;
    }

    /// Whether the args were all there and nothing is after them; refused
    /// when not.
    pub fn finished(taker: *const Taker, call: []const u8) bool {
        if (!taker.short and taker.pos == taker.bytes.len) return true;
        memory.refuse(.call_unreadable, "{s}: its args of {d} bytes are not one request's", .{
            call, taker.bytes.len,
        });
        return false;
    }
};
