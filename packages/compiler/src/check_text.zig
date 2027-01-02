//! A text that was sent in pieces counts from here on: the pieces of this
//! build are all there, and joined they hash to the text's name. A source
//! is held to its name here, once for every build; a file's facts are by
//! `save_file`, which reads them.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const limits = @import("limits.zig");

pub const Status = enum {
    ok,
    known,
    build_unknown,
    build_sealed,
    malformed,
    too_large,
    pieces_missing,
    text_differs,
};

const BuildRow = struct { sealed: bool };
const TextRow = struct { build: i64, bytes: u32, parts: u32 };
const PieceRow = struct { part: u32, part_bytes: t.Blob };

pub const Prefetch = struct {
    build: ?BuildRow,
    /// There already, from any build: who sends it need not.
    text: ?TextRow,
    /// Of this build alone.
    pieces: []const PieceRow,
};
pub const Data = struct { text_hash: []const u8, bytes: u32, parts: u32 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// Room to read a request's body in: a hash and two numbers.
const body_memory = 4096;

// [route] .check_text
// match POST /builds/:id/texts
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const sent = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{}) catch
        return null;
    return t.Message.init(.check_text, params.get("id"), sent);
}

// [prefetch] .check_text
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT sealed FROM builds WHERE id = ?1",
            .{ctx.id},
        ),
        .text = storage.query(
            TextRow,
            "SELECT build, bytes, parts FROM texts WHERE text_hash = ?1",
            .{ctx.data.text_hash},
        ),
        .pieces = storage.query_all(
            PieceRow,
            limits.parts_max,
            "SELECT part, part_bytes FROM builds JOIN pieces ON pieces.build = builds.build " ++
                "WHERE builds.id = ?1 AND pieces.text_hash = ?2 ORDER BY part LIMIT 17",
            .{ ctx.id, ctx.data.text_hash },
        ),
    };
}

comptime {
    // The LIMIT above.
    assert(limits.parts_max == 17);
}

// [handle] .check_text
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const data = ctx.data;
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    if (build.sealed) return .{ .status = .build_sealed };
    if (!limits.hash_valid(data.text_hash)) return .{ .status = .malformed };
    if (data.bytes > limits.facts_bytes_max) return .{ .status = .too_large };
    // Rule 3: a text has one way of being cut in pieces.
    if (data.parts != limits.parts_of(data.bytes)) return .{ .status = .malformed };

    if (ctx.prefetched.text) |text| {
        // This action wrote it, after the lines below.
        assert(text.build > 0);
        assert(text.parts == limits.parts_of(text.bytes));
        // The size is what the request says of it, and can be wrong.
        if (text.bytes != data.bytes) return .{ .status = .text_differs };
        return .{ .status = .known };
    }

    // Every piece, from the first on, none left out and each as long as rule
    // 3 has it. Each was held to the size its own request gave, and two
    // requests need not give the same.
    const pieces = ctx.prefetched.pieces;
    if (pieces.len != data.parts) return .{ .status = .pieces_missing };
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var bytes: usize = 0;
    for (pieces, 0..) |piece, part| {
        if (piece.part != part) return .{ .status = .pieces_missing };
        const size = limits.piece_bytes_of(data.bytes, piece.part);
        if (piece.part_bytes.bytes.len != size) return .{ .status = .pieces_missing };
        hasher.update(piece.part_bytes.bytes);
        bytes += size;
    }
    assert(bytes == data.bytes);
    // Rule 7: a text counts once its pieces hash to its name.
    if (!std.mem.eql(u8, &limits.hash_end(&hasher), data.text_hash)) {
        return .{ .status = .text_differs };
    }
    db.execute(
        "INSERT INTO texts (text_hash, build, bytes, parts) SELECT ?2, build, ?3, ?4 " ++
            "FROM builds WHERE id = ?1 AND sealed = 0",
        .{ ctx.id, data.text_hash, data.bytes, data.parts },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

// [render] .check_text
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .known => "<p id=\"answer\">known</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .build_sealed => "<p id=\"answer\">build_sealed</p>",
        .malformed => "<p id=\"answer\">malformed</p>",
        .too_large => "<p id=\"answer\">too_large</p>",
        .pieces_missing => "<p id=\"answer\">pieces_missing</p>",
        .text_differs => "<p id=\"answer\">text_differs</p>",
    }, .{});
}
