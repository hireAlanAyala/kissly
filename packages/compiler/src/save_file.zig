//! The facts of one file are saved, all of them or none: what a reader
//! found in this text under this path. The source and the facts' text each
//! came in pieces before, or are in this request: of a small file both are,
//! and it is the only request the file takes.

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

const BuildRow = struct {
    build: i64,
    made_by: i64,
    zig: u8,
    sealed: bool,
    version_highest: i64,
};
const PieceRow = struct { part: u32, part_bytes: t.Blob };
/// The source, which was whole once and hashed to its name (rule 7).
const SourceRow = struct { build: i64, bytes: u32, parts: u32 };
const ReadingRow = struct { version: i64, facts_hash: []const u8 };

pub const Prefetch = struct {
    build: ?BuildRow,
    /// Of the facts' text, as this build sent them.
    pieces: []const PieceRow,
    source: ?SourceRow,
    /// The source's last piece, when this build sent one before: of a source
    /// of one piece it is that one, or says that there are others.
    source_piece: ?PieceRow,
    /// There already: who reads this text again gets the same facts.
    reading: ?ReadingRow,
};
/// `text_hash`, `bytes` and `parts` are of the source; the last three of
/// the facts' text: the lists `facts.json_lists` gives, a line for each.
/// `source` and `facts` are the two texts as base64, each null when it was
/// sent in pieces.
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
    source: ?[]const u8 = null,
    facts: ?[]const u8 = null,
};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// Room to read a request's body in: twice the most a body is.
const body_memory = 2 * 16_384;

/// The most bytes of one list: what one value of a write holds.
const list_bytes_max = 65_535;

/// The most lists of one file: with its own row, and its source's piece and
/// text, they stay under the writes of one action (21). Facts of 200,000
/// bytes are four, and more only when single facts are thousands of bytes
/// long.
const lists_max = 16;

comptime {
    // What the server takes of one action: 21 writes, a value under 65,536
    // bytes, and all of them in an answer of 262,144.
    assert(lists_max + 3 <= 21);
    assert(list_bytes_max < 65_536);
    assert(limits.facts_bytes_max + limits.path_bytes_max + limits.piece_bytes <
        262_144 - 21 * 1024);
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
            "SELECT build, made_by, zig, sealed, (SELECT coalesce(max(version), 0) FROM files) " ++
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
        .source_piece = storage.query(
            PieceRow,
            "SELECT part, part_bytes FROM builds JOIN pieces ON pieces.build = builds.build " ++
                "WHERE builds.id = ?1 AND pieces.text_hash = ?2 " ++
                "ORDER BY pieces.part DESC LIMIT 1",
            .{ ctx.id, ctx.data.text_hash },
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
    assert(build.build > 0);
    assert(build.version_highest >= 0);
    assert(build.zig >= 1);
    assert(build.zig <= 2);
}

const piece_insert =
    "INSERT INTO pieces (build, text_hash, part, part_bytes) SELECT build, " ++
    "?2, 0, ?3 FROM builds WHERE id = ?1 AND sealed = 0";

const text_insert =
    "INSERT INTO texts (text_hash, build, bytes, parts) SELECT ?2, build, ?3, 1 " ++
    "FROM builds WHERE id = ?1 AND sealed = 0";

const file_insert =
    "INSERT INTO files (version, path, text_hash, made_by, zig, language, bytes, " ++
    "facts_hash, pieces_build) SELECT ?1, ?2, ?3, made_by, zig, ?4, ?5, ?6, ?8 " ++
    "FROM builds WHERE id = ?7 AND sealed = 0";

/// One list of facts, each a row.
const facts_insert =
    "INSERT INTO facts (version, seq, kind, lifecycle, how, flags, under, start, " ++
    "\"end\", line, number, action, name, text) SELECT ?1, value->>0, value->>1, " ++
    "value->>2, value->>3, value->>4, value->>5, value->>6, value->>7, value->>8, " ++
    "value->>9, value->>10, value->>11, value->>12 FROM json_each(?2)";

/// What is to be written: all of it, or nothing.
const Save = struct {
    version: i64,
    /// The source, when it came within the request and no build had it, and
    /// whether this build has it as a piece.
    source: ?[]const u8,
    source_piece: bool,
    /// The build whose pieces the source is.
    source_build: i64,
    read: Read,
};

const Decided = union(enum) { refused: Status, save: Save };

// [handle] .save_file
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    // Emptied when the action ends. What is read into it follows from a
    // text of at most 200,000 bytes, and a request's body.
    var memory = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer memory.deinit();

    const data = ctx.data;
    const save = switch (decide(memory.allocator(), &ctx.prefetched, &data)) {
        .refused => |why| switch (why) {
            .ok => unreachable, // `decide` gives what to save instead.
            .known => return .{ .status = .known },
            .build_unknown => return .{ .status = .build_unknown },
            .build_sealed => return .{ .status = .build_sealed },
            .made_by_other => return .{ .status = .made_by_other },
            .pieces_missing => return .{ .status = .pieces_missing },
            .text_differs => return .{ .status = .text_differs },
            .facts_differ => return .{ .status = .facts_differ },
            .facts_damaged => return .{ .status = .facts_damaged },
            .too_large => return .{ .status = .too_large },
            .malformed => return .{ .status = .malformed },
            .path_refused => return .{ .status = .path_refused },
        },
        .save => |save| save,
    };
    // Kept as `put_piece` and `check_text` would have: a text of one piece.
    if (save.source) |source| {
        assert(source.len == data.bytes);
        if (!save.source_piece) db.execute(
            piece_insert,
            .{ ctx.id, data.text_hash, t.Blob{ .bytes = source } },
            .{ .rows = 1 },
        );
        db.execute(
            text_insert,
            .{ ctx.id, data.text_hash, data.bytes },
            .{ .rows = 1 },
        );
    }
    db.execute(
        file_insert,
        .{
            save.version, data.path,                        data.text_hash, data.language,
            data.bytes,   @as([]const u8, &save.read.hash), ctx.id,         save.source_build,
        },
        .{ .rows = 1 },
    );
    // Rule 4: a file's facts are saved whole or not at all. Each list's
    // write says how many facts it holds, and one that is short saves
    // nothing of the action.
    var saved: u32 = 0;
    for (save.read.lists, save.read.counts) |list, count| {
        // Of a file with no facts, whose one list is empty.
        if (count == 0) {
            assert(save.read.facts == 0);
            continue;
        }
        db.execute(
            facts_insert,
            .{ save.version, list },
            .{ .rows = count },
        );
        saved += count;
    }
    assert(saved == save.read.facts);
    return .{ .status = .ok };
}

/// Every refusal, before anything is written.
fn decide(arena: std.mem.Allocator, rows: *const Prefetch, data: *const Data) Decided {
    const build = rows.build orelse return .{ .refused = .build_unknown };
    if (build.sealed) return .{ .refused = .build_sealed };
    // A build begun before this Kissly was put in the other's place: its
    // facts would be kept under the other's id.
    if (build.made_by != facts.made_by()) return .{ .refused = .made_by_other };
    switch (request_read(data)) {
        .good => {},
        .path_refused => return .{ .refused = .path_refused },
        .malformed => return .{ .refused = .malformed },
        .too_large => return .{ .refused = .too_large },
    }
    build_check(&build);
    const sent_source = text_sent(arena, data.source, data.bytes) catch
        return .{ .refused = .malformed };
    const sent_facts = text_sent(arena, data.facts, data.facts_bytes) catch
        return .{ .refused = .malformed };
    // Rule 6: a reading is never made twice.
    if (rows.reading) |reading| {
        assert(reading.version <= build.version_highest);
        const same = std.mem.eql(u8, reading.facts_hash, data.facts_hash);
        return .{ .refused = if (same) .known else .facts_differ };
    }
    const source = source_of(rows, data, sent_source);
    switch (source) {
        .there, .sent, .sent_again => {},
        .missing => return .{ .refused = .pieces_missing },
        .differs => return .{ .refused = .text_differs },
    }
    const facts_text = sent_facts orelse pieces: {
        if (!pieces_there(rows.pieces, data)) return .{ .refused = .pieces_missing };
        break :pieces pieces_join(arena, rows.pieces);
    };
    const read = facts_given(arena, facts_text, data) catch |err| switch (err) {
        error.OutOfMemory => @panic("no memory for the facts of one file"),
        error.TextDiffers => return .{ .refused = .text_differs },
        error.FactsDiffer => return .{ .refused = .facts_differ },
        error.FactsDamaged => return .{ .refused = .facts_damaged },
        error.TooManyLists => return .{ .refused = .too_large },
    };
    return .{ .save = .{
        .version = build.version_highest + 1,
        .source = if (source == .there) null else sent_source.?,
        .source_piece = source == .sent_again,
        .source_build = if (source == .there) source.there else build.build,
        .read = read,
    } };
}

/// A text that came within the request, or null when it did not.
fn text_sent(
    arena: std.mem.Allocator,
    base64: ?[]const u8,
    bytes: u32,
) error{Malformed}!?[]const u8 {
    const given = base64 orelse return null;
    // Rule 3: longer, it is cut in pieces.
    if (limits.parts_of(bytes) != 1) return error.Malformed;
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(given) catch return error.Malformed;
    if (size != bytes) return error.Malformed;
    const text = arena.alloc(u8, size) catch @panic("no memory for a text of one piece");
    decoder.decode(text, given) catch return error.Malformed;
    return text;
}

const SourceState = union(enum) {
    /// It was joined and hashed: the build whose pieces it is.
    there: i64,
    /// It is in this request.
    sent,
    /// The same, and this build sent it as a piece before.
    sent_again,
    missing,
    differs,
};

/// Rule 7: a source counts once it was joined and hashed, here when the
/// request has it and by `check_text` when it does not.
fn source_of(rows: *const Prefetch, data: *const Data, sent: ?[]const u8) SourceState {
    if (sent) |text| {
        if (!std.mem.eql(u8, &limits.hash_of(text), data.text_hash)) return .differs;
    }
    if (rows.source) |source| {
        // Either action wrote the row, of a build that had begun.
        assert(source.build > 0);
        // The size is what the request says of it, and can be wrong.
        if (source.bytes != data.bytes) {
            assert(sent == null); // It has the hash, so it is the text.
            return .missing;
        }
        // It is cut in the one way (rule 3).
        assert(source.parts == data.parts);
        return .{ .there = source.build };
    }
    const text = sent orelse return .missing;
    const piece = rows.source_piece orelse return .sent;
    // A piece of a text said to be longer is kept before anybody can hash it,
    // and rule 2 lets no one mend it: this build cannot have the text. Nor
    // may one stay beside it, as `check_text` and `put_piece` have it.
    if (piece.part > 0) return .differs;
    if (!std.mem.eql(u8, piece.part_bytes.bytes, text)) return .differs;
    return .sent_again;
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

/// The facts in the text, when they are the ones they were said to be.
fn facts_given(
    memory: std.mem.Allocator,
    text: []const u8,
    data: *const Data,
) error{ OutOfMemory, TextDiffers, FactsDiffer, FactsDamaged, TooManyLists }!Read {
    // `text_sent` or `pieces_there` asked for it.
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
