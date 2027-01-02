//! A text that was sent in pieces counts from here on: the pieces of this
//! build are all there, and joined they hash to the text's name. A source
//! is held to its name here, once for every build; a file's facts are by
//! `save_file`, which reads them.
//!
//! A text longer than one action reads is hashed in steps, each a request
//! like the one before: what the hash has come to is kept, a row a step, and
//! the next request goes on from the last.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const limits = @import("limits.zig");
const parts = @import("parts.zig");

pub const Status = enum {
    ok,
    /// The pieces of one step are hashed, and there are others: ask again.
    more,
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
const HashingRow = struct { pieces_done: u32, state: t.Blob };
const PieceRow = struct { part: u32, part_bytes: t.Blob };

pub const Prefetch = struct {
    build: ?BuildRow,
    /// There already, from any build: who sends it need not.
    text: ?TextRow,
    /// How far this build has come, when the text is longer than one step.
    hashing: ?HashingRow,
    /// Of this build alone, from there on.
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
        .hashing = storage.query(
            HashingRow,
            "SELECT pieces_done, state FROM builds JOIN hashing " ++
                "ON hashing.build = builds.build WHERE builds.id = ?1 " ++
                "AND hashing.text_hash = ?2 ORDER BY pieces_done DESC LIMIT 1",
            .{ ctx.id, ctx.data.text_hash },
        ),
        .pieces = storage.query_all(
            PieceRow,
            17,
            "SELECT part, part_bytes FROM builds JOIN pieces ON pieces.build = builds.build " ++
                "WHERE builds.id = ?1 AND pieces.text_hash = ?2 AND pieces.part >= " ++
                "coalesce((SELECT max(pieces_done) FROM hashing " ++
                "WHERE hashing.build = builds.build AND hashing.text_hash = ?2), 0) " ++
                "ORDER BY part LIMIT 17",
            .{ ctx.id, ctx.data.text_hash },
        ),
    };
}

comptime {
    // The LIMIT above: a step, and whether there is a piece after it.
    assert(limits.hash_step_parts + 1 == 17);
}

// [handle] .check_text
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const data = ctx.data;
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    if (build.sealed) return .{ .status = .build_sealed };
    if (!limits.hash_valid(data.text_hash)) return .{ .status = .malformed };
    if (data.bytes > limits.source_bytes_max) return .{ .status = .too_large };
    // Rule 3: a text has one way of being cut in pieces.
    const cut = limits.pieces(data.bytes);
    if (data.parts != cut.count()) return .{ .status = .malformed };

    if (ctx.prefetched.text) |text| {
        // This action wrote it, after the lines below.
        assert(text.build > 0);
        assert(text.parts == limits.pieces(text.bytes).count());
        // The size is what the request says of it, and can be wrong.
        if (text.bytes != data.bytes) return .{ .status = .text_differs };
        return .{ .status = .known };
    }

    const done: u32 = if (ctx.prefetched.hashing) |*row| done: {
        hashing_check(row);
        break :done row.pieces_done;
    } else 0;
    // A step is taken of a longer text only, so this request says another
    // size of it than one before.
    if (done >= data.parts) return .{ .status = .text_differs };
    var hasher = if (ctx.prefetched.hashing) |*row|
        parts.hash_resume(row.state.bytes, @as(u64, done) * limits.piece_bytes)
    else
        std.crypto.hash.sha2.Sha256.init(.{});
    const run = step_hash(&hasher, cut, done, ctx.prefetched.pieces) catch
        return .{ .status = .pieces_missing };

    if (!run.whole()) {
        var state: [parts.hash_state_bytes_max]u8 = undefined;
        db.execute(
            "INSERT INTO hashing (build, text_hash, pieces_done, state) SELECT build, " ++
                "?2, ?3, ?4 FROM builds WHERE id = ?1 AND sealed = 0",
            .{
                ctx.id,
                data.text_hash,
                run.next,
                t.Blob{ .bytes = parts.hash_save(&hasher, &state) },
            },
            .{ .rows = 1 },
        );
        return .{ .status = .more, .keep = true };
    }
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

/// What this action wrote, one step or more after the first.
fn hashing_check(row: *const HashingRow) void {
    assert(row.pieces_done > 0);
    assert(row.pieces_done % limits.hash_step_parts == 0);
    assert(row.pieces_done < limits.pieces(limits.source_bytes_max).count());
    assert(row.state.bytes.len == 32);
}

/// The pieces of this step, hashed: from the first that is not on, each right
/// for its place. Each was held to the size its own request gave, and two
/// requests need not give the same.
fn step_hash(
    hasher: *std.crypto.hash.sha2.Sha256,
    cut: parts.Cut,
    done: u32,
    pieces: []const PieceRow,
) !parts.Run {
    assert(done < cut.count());
    var run = parts.Run.from(cut, done);
    for (pieces, 0..) |*piece, index| {
        // After a step there is the next one's first, and after the text's
        // last there is none: asked for, it is refused.
        if (index == limits.hash_step_parts and !run.whole()) break;
        try run.take(piece.part, piece.part_bytes.bytes.len);
        hasher.update(piece.part_bytes.bytes);
    }
    if (!run.whole() and run.next - done < limits.hash_step_parts) return error.PartMissing;
    return run;
}

// [render] .check_text
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .more => "<p id=\"answer\">more</p>",
        .known => "<p id=\"answer\">known</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .build_sealed => "<p id=\"answer\">build_sealed</p>",
        .malformed => "<p id=\"answer\">malformed</p>",
        .too_large => "<p id=\"answer\">too_large</p>",
        .pieces_missing => "<p id=\"answer\">pieces_missing</p>",
        .text_differs => "<p id=\"answer\">text_differs</p>",
    }, .{});
}
