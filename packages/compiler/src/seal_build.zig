//! A build is ended: every file it said it is made of is named, and each was
//! read by the Kissly the build is of. Its generated files are made here, of
//! the facts of those files and of three texts beside them, and are kept with
//! it. From here on it is shown, and takes nothing more.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const facts = @import("compile_facts.zig");
const files_made = @import("compile_files.zig");
const limits = @import("limits.zig");

pub const Status = enum {
    ok,
    exists,
    inputs_differ,
    build_unknown,
    malformed,
    made_by_other,
    names_short,
    files_missing,
    inputs_missing,
    input_damaged,
    not_emittable,
    too_large,
};

const BuildRow = struct {
    build: i64,
    made_by: i64,
    zig: u8,
    files: u32,
    sealed: bool,
    named: u32,
    /// Of the files the build named, those nobody has read as it reads them.
    unread: u32,
    /// Of the three texts, those a sealed build was made of.
    inputs: u32,
    /// What the rows below take, were all of them given.
    bytes: i64,
};
const FileRow = struct {
    version: i64,
    path: []const u8,
    text_hash: []const u8,
    language: u8,
    bytes: u32,
    facts_hash: []const u8,
};
const PieceRow = struct { text_hash: []const u8, part: u32, part_bytes: t.Blob };

pub const Prefetch = struct {
    build: ?BuildRow,
    /// By their paths, and the facts of each in their order. Like the pieces,
    /// none when they are more than is given at once.
    files: []const FileRow,
    facts: []const facts.Row,
    pieces: []const PieceRow,
};
/// The hash of each text, which is sent in pieces and checked as a file's is
/// (`check_text`): `:operations`, `:options` and `:project`.
pub const Data = struct {
    operations: []const u8,
    options: []const u8,
    project: []const u8,
};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// Room to read a request's body in: three hashes.
const body_memory = 4096;

/// What a row takes of an action's room beside its texts: nine bytes for a
/// number, three for a text.
const file_row_bytes = 3 * 9 + 3 * 3 + 2 * 32;
const fact_row_bytes = 11 * 9 + 3 * 3;
const piece_row_bytes = 9 + 2 * 3 + 32;

comptime {
    // The numbers in the SQL below, and its LIMITs.
    assert(file_row_bytes == 100);
    assert(fact_row_bytes == 108);
    assert(piece_row_bytes == 47);
    assert(limits.seal_bytes_max == 150_000);
    assert(limits.seal_bytes_max / file_row_bytes == 1500);
    assert(limits.seal_bytes_max / fact_row_bytes == 1388);
    // Three texts, and no row is without one but an empty text's.
    assert(@as(u32, 3) * limits.parts_max == 51);
}

// [route] .seal_build
// match POST /builds/:id/seal
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const sent = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{}) catch
        return null;
    return t.Message.init(.seal_build, params.get("id"), sent);
}

/// The readings of a build's files, each as the build reads it. A name that
/// begins with `:` is another input of the build, and no file has one.
const readings_sql =
    "FROM builds JOIN named ON named.build = builds.build JOIN files " ++
    "ON files.path = named.path AND files.text_hash = named.text_hash " ++
    "AND files.made_by = builds.made_by AND files.zig = builds.zig ";

/// The pieces that were joined and hashed when the text was checked.
const pieces_sql =
    "FROM texts JOIN pieces ON pieces.build = texts.build " ++
    "AND pieces.text_hash = texts.text_hash AND pieces.part < texts.parts " ++
    "WHERE texts.text_hash IN (?2, ?3, ?4) ";

/// What the rows of the files, the facts and the pieces take.
const bytes_sql =
    "((SELECT coalesce(sum(100 + octet_length(files.path)), 0) " ++ readings_sql ++
    "WHERE builds.id = ?1) + (SELECT coalesce(sum(108 + octet_length(facts.action) " ++
    "+ octet_length(facts.name) + octet_length(facts.text)), 0) " ++ readings_sql ++
    "JOIN facts ON facts.version = files.version WHERE builds.id = ?1) " ++
    "+ (SELECT coalesce(sum(47 + octet_length(part_bytes)), 0) " ++ pieces_sql ++ "))";

// [prefetch] .seal_build
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT build, made_by, zig, files, sealed, (SELECT count(*) FROM named " ++
                "WHERE named.build = builds.build AND substr(path, 1, 1) <> ':') AS named, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND substr(named.path, 1, 1) <> ':' AND NOT EXISTS (" ++
                "SELECT 1 FROM files WHERE files.path = named.path " ++
                "AND files.text_hash = named.text_hash " ++
                "AND files.made_by = builds.made_by AND files.zig = builds.zig)) AS unread, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND (named.path, named.text_hash) IN (VALUES (':operations', ?2), " ++
                "(':options', ?3), (':project', ?4))) AS inputs, " ++ bytes_sql ++ " AS bytes " ++
                "FROM builds WHERE id = ?1",
            .{ ctx.id, ctx.data.operations, ctx.data.options, ctx.data.project },
        ),
        .files = storage.query_all(
            FileRow,
            1500,
            "SELECT files.version, files.path, files.text_hash, files.language, " ++
                "files.bytes, files.facts_hash " ++ readings_sql ++
                "WHERE builds.id = ?1 AND builds.sealed = 0 AND " ++ bytes_sql ++
                " <= 150000 ORDER BY named.path LIMIT 1500",
            .{ ctx.id, ctx.data.operations, ctx.data.options, ctx.data.project },
        ),
        .facts = storage.query_all(
            facts.Row,
            1388,
            "SELECT facts.version, seq, kind, lifecycle, how, flags, under, start, \"end\", " ++
                "line, number, action, name, text " ++ readings_sql ++
                "JOIN facts ON facts.version = files.version " ++
                "WHERE builds.id = ?1 AND builds.sealed = 0 AND " ++ bytes_sql ++
                " <= 150000 ORDER BY named.path, seq LIMIT 1388",
            .{ ctx.id, ctx.data.operations, ctx.data.options, ctx.data.project },
        ),
        .pieces = storage.query_all(
            PieceRow,
            51,
            "SELECT texts.text_hash, part, part_bytes " ++ pieces_sql ++ "AND " ++ bytes_sql ++
                " <= 150000 ORDER BY texts.text_hash, part LIMIT 51",
            .{ ctx.id, ctx.data.operations, ctx.data.options, ctx.data.project },
        ),
    };
}

// [handle] .seal_build
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const data = ctx.data;
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    build_check(&build);
    for ([_][]const u8{ data.operations, data.options, data.project }) |hash| {
        if (!limits.hash_valid(hash)) return .{ .status = .malformed };
    }
    // The same request again, whose answer was lost. What it asked for holds,
    // and no action takes a row away.
    if (build.sealed) {
        assert(build.named == build.files);
        assert(build.unread == 0);
        if (build.inputs < files_made.inputs.len) return .{ .status = .inputs_differ };
        return .{ .status = .exists };
    }
    assert(build.inputs == 0);
    // A build begun before this Kissly was put in the other's place.
    if (build.made_by != facts.made_by()) return .{ .status = .made_by_other };
    // Rule 8: a build ends with every file it said it has, named and read.
    if (build.named < build.files) return .{ .status = .names_short };
    if (build.unread > 0) return .{ .status = .files_missing };
    assert(build.named == build.files);
    if (build.bytes > limits.seal_bytes_max) return .{ .status = .too_large };

    // Emptied when the action ends. What is made in it follows from rows of at
    // most 150,000 bytes.
    var memory = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer memory.deinit();

    const arena = memory.allocator();
    const made = files_of(arena, &build, &ctx.prefetched, &data) catch |err| switch (err) {
        error.OutOfMemory => @panic("no memory for the files of a build"),
        error.InputsMissing => return .{ .status = .inputs_missing },
    };
    const texts = switch (made) {
        .made => |texts| texts,
        .input_damaged => return .{ .status = .input_damaged },
        .not_emittable => return .{ .status = .not_emittable },
        .too_large => return .{ .status = .too_large },
    };
    // Rule 9: a build says what it was made of.
    db.execute(
        "INSERT INTO named (build, path, text_hash) SELECT build, column1, column2 " ++
            "FROM builds CROSS JOIN (VALUES (':operations', ?2), (':options', ?3), " ++
            "(':project', ?4)) WHERE id = ?1 AND sealed = 0",
        .{ ctx.id, data.operations, data.options, data.project },
        .{ .rows = files_made.inputs.len },
    );
    output_write(db, ctx.id, "project", texts.project);
    output_write(db, ctx.id, "manifest", texts.manifest);
    // Rule 2: the one row that is ever changed, once and from 0 to 1. It is
    // the last write of a build: every action that writes asks for 0.
    db.execute(
        "UPDATE builds SET sealed = 1 WHERE id = ?1 AND sealed = 0",
        .{ctx.id},
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

/// What `start_build` and `name_files` let in.
fn build_check(build: *const BuildRow) void {
    assert(build.build > 0);
    assert(build.zig >= 1);
    assert(build.zig <= 2);
    assert(build.named <= build.files);
    assert(build.unread <= build.named);
    assert(build.inputs <= files_made.inputs.len);
    assert(build.bytes >= 0);
}

/// The generated files, of every row.
fn files_of(
    arena: std.mem.Allocator,
    build: *const BuildRow,
    rows: *const Prefetch,
    data: *const Data,
) error{ OutOfMemory, InputsMissing }!files_made.Made {
    // All were given: they take no more than is given at once.
    assert(rows.files.len == build.files);
    const list = try arena.alloc(facts.File, rows.files.len);
    var next: usize = 0;
    for (rows.files, list) |*row, *file| {
        const first = next;
        while (next < rows.facts.len and rows.facts[next].version == row.version) next += 1;
        file.* = .{
            .path = row.path,
            .language = @enumFromInt(row.language),
            .bytes = row.bytes,
            .text_hash = std.fmt.parseInt(u128, row.text_hash, 16) catch unreachable,
            .made_by = facts.made_by(),
            .facts = try facts.facts_of_rows(arena, rows.facts[first..next]),
        };
        // What `save_file` found in the text, whole and unchanged (rule 4).
        const hash = std.fmt.parseInt(u128, row.facts_hash, 16) catch unreachable;
        assert(file.hash() == hash);
    }
    // Each fact is of one of the files.
    assert(next == rows.facts.len);
    facts.files_check(list);
    return files_made.files_make(arena, &.{
        .files = list,
        .zig = if (build.zig == 1) .server else .process,
        .operations = try text_of(arena, rows.pieces, data.operations),
        .options = try text_of(arena, rows.pieces, data.options),
        .project = try text_of(arena, rows.pieces, data.project),
    });
}

/// One of the three texts, of its pieces.
fn text_of(
    arena: std.mem.Allocator,
    pieces: []const PieceRow,
    hash: []const u8,
) error{ OutOfMemory, InputsMissing }![]const u8 {
    var text = std.ArrayList(u8).init(arena);
    var parts: u32 = 0;
    for (pieces) |*piece| {
        if (!std.mem.eql(u8, piece.text_hash, hash)) continue;
        assert(piece.part == parts);
        try text.appendSlice(piece.part_bytes.bytes);
        parts += 1;
    }
    // Nobody checked it: no build holds it whole.
    if (parts == 0) return error.InputsMissing;
    // Rule 7: `check_text` joined these pieces and they hashed to its name.
    assert(std.mem.eql(u8, &limits.hash_of(text.items), hash));
    return text.items;
}

/// One generated file, in parts.
fn output_write(db: *t.Db, id: ?u128, name: []const u8, text: []const u8) void {
    assert(text.len > 0);
    assert(text.len <= limits.outputs_bytes_max);
    var parts: files_made.PartIterator = .{ .rest = text };
    var written: usize = 0;
    var part: u32 = 0;
    while (parts.next()) |part_text| : (part += 1) {
        assert(part < limits.output_parts_max);
        // Joined, the parts are the text that was made.
        assert(part_text.ptr == text[written..].ptr);
        db.execute(
            "INSERT INTO outputs (build, path, part, text) SELECT build, ?2, ?3, ?4 " ++
                "FROM builds WHERE id = ?1 AND sealed = 0",
            .{ id, name, part, part_text },
            .{ .rows = 1 },
        );
        written += part_text.len;
    }
    assert(part > 0);
    assert(written == text.len);
}

// [render] .seal_build
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .exists => "<p id=\"answer\">exists</p>",
        .inputs_differ => "<p id=\"answer\">inputs_differ</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .malformed => "<p id=\"answer\">malformed</p>",
        .made_by_other => "<p id=\"answer\">made_by_other</p>",
        .names_short => "<p id=\"answer\">names_short</p>",
        .files_missing => "<p id=\"answer\">files_missing</p>",
        .inputs_missing => "<p id=\"answer\">inputs_missing</p>",
        .input_damaged => "<p id=\"answer\">input_damaged</p>",
        .not_emittable => "<p id=\"answer\">not_emittable</p>",
        .too_large => "<p id=\"answer\">too_large</p>",
    }, .{});
}
