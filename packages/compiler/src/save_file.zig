//! The facts of one file are saved, all of them or none: what a reader
//! found in this text under this path. They came in as the pieces of a text
//! of their own.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const facts = @import("compile_facts.zig");
const limits = @import("limits.zig");
const take = @import("compile_take.zig");

pub const Status = enum {
    ok,
    known,
    build_unknown,
    build_sealed,
    made_by_other,
    pieces_missing,
    /// The pieces of the facts' text are wrong: this build's, and the next
    /// one has its own.
    text_differs,
    /// The facts are not what the sender found, and no second build mends it.
    facts_differ,
    facts_damaged,
    too_large,
    malformed,
    path_refused,
};

const BuildRow = struct { made_by: i64, zig: u8, sealed: bool, version_highest: i64 };
const PieceRow = struct { part: u32, part_bytes: t.Blob };
/// The source, whose pieces were joined and hash to its name (`check_text`).
const SourceRow = struct { build: i64, bytes: u32, parts: u32 };
const ReadingRow = struct { version: i64, facts_hash: []const u8 };

pub const Prefetch = struct {
    build: ?BuildRow,
    /// Of the facts' text, as this build sent them.
    pieces: []const PieceRow,
    source: ?SourceRow,
    /// There already: who reads this text again gets the same facts.
    reading: ?ReadingRow,
};
/// `text_hash`, `bytes` and `parts` are of the source; the last three of
/// the facts' text: the lists `facts.json_lists` gives, a line for each.
pub const Data = struct {
    path: []const u8,
    text_hash: []const u8,
    bytes: u32,
    parts: u32,
    language: u8,
    facts_text_hash: []const u8,
    facts_parts: u32,
    facts_bytes: u32,
    /// What whoever read the source found, to be held to what is saved.
    facts_hash: []const u8,
};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// Room to read a request's body in: a path, three hashes and five numbers.
const body_memory = 4096;

/// The most bytes of one list: what one value of a write holds.
const list_bytes_max = 65_535;

/// The most lists of one file: with its own row they stay under the writes
/// of one action (21). Facts of 200,000 bytes are four, and more only when
/// single facts are thousands of bytes long.
const lists_max = 16;

comptime {
    // What the server takes of one action: 21 writes, a value under 65,536
    // bytes, and all of them in an answer of 262,144.
    assert(lists_max + 1 <= 21);
    assert(list_bytes_max < 65_536);
    assert(limits.facts_bytes_max + limits.path_bytes_max < 262_144 - 21 * 1024);
}

// [route] .save_file
// match POST /builds/:id/files
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const sent = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{}) catch
        return null;
    return t.Message.init(.save_file, params.get("id"), sent);
}

// [prefetch] .save_file
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT made_by, zig, sealed, (SELECT coalesce(max(version), 0) FROM files) " ++
                "AS version_highest FROM builds WHERE id = ?1",
            .{ctx.id},
        ),
        .pieces = storage.query_all(
            PieceRow,
            limits.facts_parts_max,
            "SELECT part, part_bytes FROM builds JOIN pieces ON pieces.build = builds.build " ++
                "WHERE builds.id = ?1 AND pieces.text_hash = ?2 ORDER BY part LIMIT 17",
            .{ ctx.id, ctx.data.facts_text_hash },
        ),
        .source = storage.query(
            SourceRow,
            "SELECT build, bytes, parts FROM texts WHERE text_hash = ?1",
            .{ctx.data.text_hash},
        ),
        .reading = storage.query(
            ReadingRow,
            "SELECT files.version, files.facts_hash FROM files, builds " ++
                "WHERE builds.id = ?1 AND files.path = ?2 AND files.text_hash = ?3 " ++
                "AND files.made_by = builds.made_by " ++
                "AND files.zig = builds.zig",
            .{ ctx.id, ctx.data.path, ctx.data.text_hash },
        ),
    };
}

/// What `start_build` let in.
fn build_check(build: *const BuildRow) void {
    assert(build.version_highest >= 0);
    assert(build.zig >= 1);
    assert(build.zig <= 2);
}

/// One list of facts, each a row.
const facts_insert =
    "INSERT INTO facts (version, seq, kind, lifecycle, how, flags, under, start, " ++
    "\"end\", line, number, action, name, text) SELECT ?1, value->>0, value->>1, " ++
    "value->>2, value->>3, value->>4, value->>5, value->>6, value->>7, value->>8, " ++
    "value->>9, value->>10, value->>11, value->>12 FROM json_each(?2)";

// [handle] .save_file
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const data = ctx.data;
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    if (build.sealed) return .{ .status = .build_sealed };
    // A build begun before this Kissly was put in the other's place: its
    // facts would be kept under the other's id.
    if (build.made_by != facts.made_by()) return .{ .status = .made_by_other };
    switch (request_read(&data)) {
        .good => {},
        .path_refused => return .{ .status = .path_refused },
        .malformed => return .{ .status = .malformed },
        .too_large => return .{ .status = .too_large },
    }
    build_check(&build);
    // Rule 6: a reading is never made twice.
    if (ctx.prefetched.reading) |reading| {
        assert(reading.version <= build.version_highest);
        if (!std.mem.eql(u8, reading.facts_hash, data.facts_hash)) {
            return .{ .status = .facts_differ };
        }
        return .{ .status = .known };
    }
    // Rule 7: a source counts once it was joined and hashed.
    const source = ctx.prefetched.source orelse return .{ .status = .pieces_missing };
    if (source.bytes != data.bytes) return .{ .status = .pieces_missing };
    // `check_text` wrote the row, of a build that had begun and a text that is
    // cut in the one way (rule 3).
    assert(source.build > 0);
    assert(source.parts == data.parts);
    if (!pieces_there(ctx.prefetched.pieces, &data)) return .{ .status = .pieces_missing };

    // Emptied when the action ends. What is read into it follows from a
    // text of at most 200,000 bytes.
    var memory = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer memory.deinit();

    const pieces = ctx.prefetched.pieces;
    const read = facts_given(memory.allocator(), pieces, &data) catch |err| switch (err) {
        error.OutOfMemory => @panic("no memory for the facts of one file"),
        error.TextDiffers => return .{ .status = .text_differs },
        error.FactsDiffer => return .{ .status = .facts_differ },
        error.FactsDamaged => return .{ .status = .facts_damaged },
        error.TooManyLists => return .{ .status = .too_large },
    };

    const version = build.version_highest + 1;
    assert(version > build.version_highest);
    db.execute(
        "INSERT INTO files (version, path, text_hash, made_by, zig, language, bytes, " ++
            "facts_hash, pieces_build) SELECT ?1, ?2, ?3, made_by, zig, ?4, ?5, ?6, ?8 " ++
            "FROM builds WHERE id = ?7 AND sealed = 0",
        .{
            version,    data.path,                   data.text_hash, data.language,
            data.bytes, @as([]const u8, &read.hash), ctx.id,         source.build,
        },
        .{ .rows = 1 },
    );
    // Rule 4: a file's facts are saved whole or not at all. Each list's
    // write says how many facts it holds, and one that is short saves
    // nothing of the action.
    var saved: u32 = 0;
    for (read.lists, read.counts) |list, count| {
        // Of a file with no facts, whose one list is empty.
        if (count == 0) {
            assert(read.facts == 0);
            continue;
        }
        db.execute(
            facts_insert,
            .{ version, list },
            .{ .rows = count },
        );
        saved += count;
    }
    assert(saved == read.facts);
    return .{ .status = .ok };
}

/// What is wrong with what was sent, before any row is looked at.
fn request_read(data: *const Data) enum { good, path_refused, malformed, too_large } {
    if (!limits.path_valid(data.path)) return .path_refused;
    if (!limits.hash_valid(data.text_hash)) return .malformed;
    if (!limits.hash_valid(data.facts_text_hash)) return .malformed;
    if (!limits.hash_valid(data.facts_hash)) return .malformed;
    // The numbers of `facts.Language`.
    _ = std.meta.intToEnum(facts.Language, data.language) catch return .malformed;
    if (data.bytes > limits.source_bytes_max) return .too_large;
    if (data.facts_bytes > limits.facts_bytes_max) return .too_large;
    if (data.parts != limits.parts_of(data.bytes)) return .malformed;
    if (data.facts_parts != limits.parts_of(data.facts_bytes)) return .malformed;
    return .good;
}

/// Whether every piece of the facts' text is there: the first, the last,
/// and each between them, each as long as it is to be. Their number alone
/// does not say it: how long a text is, each request claims for itself, so
/// part 1 can be there without part 0, or be a shorter text's last.
fn pieces_there(pieces: []const PieceRow, data: *const Data) bool {
    if (pieces.len != data.facts_parts) return false;
    for (pieces, 0..) |piece, part| {
        if (piece.part != part) return false;
        const size = limits.piece_bytes_of(data.facts_bytes, piece.part);
        if (piece.part_bytes.bytes.len != size) return false;
    }
    return true;
}

/// The facts in the pieces, when they are the ones they were said to be.
fn facts_given(
    memory: std.mem.Allocator,
    pieces: []const PieceRow,
    data: *const Data,
) error{ OutOfMemory, TextDiffers, FactsDiffer, FactsDamaged, TooManyLists }!Read {
    const text = pieces_join(memory, pieces);
    // Each piece has its length: `pieces_there`.
    assert(text.len == data.facts_bytes);
    const text_hash = limits.hash_of(text);
    if (!std.mem.eql(u8, &text_hash, data.facts_text_hash)) return error.TextDiffers;
    const read = try facts_read(memory, text, data);
    // The hash kept is of the facts that are saved, and never the one that
    // came.
    if (!std.mem.eql(u8, &read.hash, data.facts_hash)) return error.FactsDiffer;
    return read;
}

/// The pieces as the one text they are of. There are as many as the text
/// has parts, in order of their part.
fn pieces_join(memory: std.mem.Allocator, pieces: []const PieceRow) []const u8 {
    assert(pieces.len > 0);
    assert(pieces.len <= limits.facts_parts_max);
    const bytes_max = pieces.len * limits.piece_bytes;
    var text = std.ArrayList(u8).initCapacity(memory, bytes_max) catch
        @panic("no memory for the text of one file's facts");
    for (pieces, 0..) |piece, part| {
        // None is left out: `pieces_there`.
        assert(piece.part == part);
        assert(piece.part_bytes.bytes.len <= limits.piece_bytes);
        text.appendSliceAssumeCapacity(piece.part_bytes.bytes);
    }
    return text.items;
}

const Read = struct {
    lists: []const []const u8,
    /// The facts of each list.
    counts: []const u32,
    facts: usize,
    hash: [32]u8,
};

/// The facts in `text`, which are only what a reader could have made of a
/// source of this size: their numbers are of their enums, each is under one
/// before it, and they are written in the one way there is.
fn facts_read(
    memory: std.mem.Allocator,
    text: []const u8,
    data: *const Data,
) error{ OutOfMemory, FactsDamaged, TooManyLists }!Read {
    var lists = std.ArrayList([]const u8).init(memory);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (lists.items.len == lists_max) return error.TooManyLists;
        try lists.append(line);
    }
    // A text has a line, if an empty one.
    assert(lists.items.len > 0);
    const all = try facts.json_read(memory, lists.items);
    for (all) |fact| {
        if (fact.end > data.bytes) return error.FactsDamaged;
        // What follows another file is never kept under this one.
        switch (fact.kind) {
            .plan, .server_parameter => return error.FactsDamaged,
            else => {},
        }
    }
    // Nor what no list of a build could be made of when it is sealed: an
    // annotation's facts that no reader puts under it.
    if (!take.takeable(all)) return error.FactsDamaged;
    assert(facts.facts_own(all).len == all.len);
    const file: facts.File = .{
        .path = data.path,
        .language = @enumFromInt(data.language),
        .bytes = data.bytes,
        .text_hash = std.fmt.parseInt(u128, data.text_hash, 16) catch unreachable,
        .made_by = facts.made_by(),
        .facts = all,
    };
    const again = facts.json_lists(memory, &file, list_bytes_max) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TextNotUtf8, error.FactTooLong => return error.FactsDamaged,
    };
    // Cut where a reader would not cut it.
    if (again.len != lists.items.len) return error.FactsDamaged;
    for (again, lists.items) |ours, theirs| {
        if (!std.mem.eql(u8, ours, theirs)) return error.FactsDamaged;
    }
    const counts = try memory.alloc(u32, lists.items.len);
    // A list goes on where the one before it stopped.
    var next: usize = all.len;
    var index = lists.items.len;
    while (index > 0) {
        index -= 1;
        const first = if (all.len == 0) 0 else list_first(lists.items[index]);
        assert(first <= next);
        counts[index] = @intCast(next - first);
        next = first;
    }
    assert(next == 0);
    return .{
        .lists = lists.items,
        .counts = counts,
        .facts = all.len,
        .hash = std.fmt.bytesToHex(std.mem.toBytes(std.mem.nativeToBig(u128, file.hash())), .lower),
    };
}

/// The place of a list's first fact in the file, which each fact begins
/// with: `[[0,` of a list that was read, and holds one.
fn list_first(list: []const u8) usize {
    assert(std.mem.startsWith(u8, list, "[["));
    const end = std.mem.indexOfScalar(u8, list, ',').?;
    return std.fmt.parseInt(u32, list[2..end], 10) catch unreachable;
}

// [render] .save_file
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .known => "<p id=\"answer\">known</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .made_by_other => "<p id=\"answer\">made_by_other</p>",
        .build_sealed => "<p id=\"answer\">build_sealed</p>",
        .pieces_missing => "<p id=\"answer\">pieces_missing</p>",
        .text_differs => "<p id=\"answer\">text_differs</p>",
        .facts_differ => "<p id=\"answer\">facts_differ</p>",
        .facts_damaged => "<p id=\"answer\">facts_damaged</p>",
        .too_large => "<p id=\"answer\">too_large</p>",
        .malformed => "<p id=\"answer\">malformed</p>",
        .path_refused => "<p id=\"answer\">path_refused</p>",
    }, .{});
}
