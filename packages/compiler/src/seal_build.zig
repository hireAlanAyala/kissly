//! A build is ended: every file it said it is made of is named, each was read
//! by the Kissly the build is of, and the lines of every action are made
//! (`make_part`). What an action's part could not ask is asked here: what holds
//! of the actions together. The lines of the whole build are written, which
//! begin and end each section of its files. From here on it is shown, and takes
//! nothing more.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const emit = @import("compile_emit.zig");
const facts = @import("compile_facts.zig");
const files_made = @import("compile_files.zig");
const limits = @import("limits.zig");
const lines = @import("compile_lines.zig");

pub const Status = enum {
    ok,
    /// Both generated files are, line for line, those of the build whose
    /// files the caller holds.
    ok_held,
    exists,
    build_unknown,
    malformed,
    made_by_other,
    names_short,
    files_missing,
    /// Not every line of its actions is made.
    parts_missing,
    input_damaged,
    not_emittable,
};

const BuildRow = struct {
    build: i64,
    made_by: i64,
    files: u32,
    plans: u32,
    sealed: bool,
    named: u32,
    named_plans: u32,
    /// Whether it named the numbers of its actions, and its options.
    named_apart: u32,
    /// Of what the build named, what nobody has read as it reads it.
    unread: u32,
};
/// How far the parts that are made have come: the last's row.
const DoneRow = struct { made_to: u32, checksum: u32, statuses_to: u32 };
/// What of the actions is so only of all of them together.
const WholeRow = struct {
    actions: u32,
    number_last: u32,
    /// How many names the numbers are of.
    names: u32,
    statuses: u32,
    /// Facts of an action that has no number.
    unnumbered: u32,
    /// What a worker names and is a worker itself.
    workers_named: u32,
    /// Plans of a file that the build has not, or with nothing in them.
    plans_loose: u32,
};
/// Of the lines that the parts made.
const LinesRow = struct { sets: u32, writes: u32, works: u32, routes: u32, handlers: u32 };
const OptionsRow = struct { text: t.Blob };
/// Of the sealed build the caller holds the files of: how many sets of lines it
/// has beside its own, how many of these are this one's, and the hash of its
/// own.
const HeldRow = struct { sets: u32, same: u32, lines_hash: []const u8 };

pub const Prefetch = struct {
    build: ?BuildRow,
    done: ?DoneRow,
    whole: ?WholeRow,
    lines: ?LinesRow,
    options: ?OptionsRow,
    held: ?HeldRow,
};
pub const Data = struct {
    /// The id of an earlier build, when the caller has both files of it. When
    /// this build's are the same, nobody need fetch them.
    held: ?[]const u8 = null,
};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// Room to read a request's body in: an id.
const body_memory = 4096;

comptime {
    // The numbers in the SQL below.
    assert(lines.number_build == -1);
    assert(@intFromEnum(lines.Section.mutation_true) == 3);
    assert(@intFromEnum(lines.Section.worker_true) == 4);
    assert(@intFromEnum(lines.Section.routes) == 8);
    assert(@intFromEnum(lines.Section.handlers) == 16);
    for (files_made.kinds_unused, [_]u8{ 9, 10, 64, 65, 66, 67, 68 }) |kind, number| {
        assert(@intFromEnum(kind) == number);
    }
    assert(@intFromEnum(facts.Kind.annotation) == 1);
    assert(@intFromEnum(facts.Lifecycle.worker) == 5);
    assert(@intFromEnum(facts.Kind.directive) == 2);
    assert(@intFromEnum(facts.Directive.What.failed) == 4);
    assert(@intFromEnum(facts.Kind.call) == 4);
    assert(@intFromEnum(facts.Call.What.action) == 2);
    assert(@intFromEnum(facts.Kind.status) == 7);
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

// [prefetch] .seal_build
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT build, made_by, files, plans, sealed, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND substr(path, 1, 1) <> ':') AS named, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND substr(path, 1, 6) = ':plan/') AS named_plans, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND path IN (':operations', ':options')) AS named_apart, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND named.path <> ':options' AND NOT EXISTS (" ++
                "SELECT 1 FROM files WHERE files.path = named.path " ++
                "AND files.text_hash = named.text_hash " ++
                "AND files.made_by = builds.made_by AND files.zig = builds.zig)) AS unread " ++
                "FROM builds WHERE id = ?1",
            .{ctx.id},
        ),
        .done = storage.query(
            DoneRow,
            "SELECT made_to, checksum, statuses_to FROM builds JOIN parts_made USING (build) " ++
                "WHERE id = ?1 ORDER BY part DESC LIMIT 1",
            .{ctx.id},
        ),
        .whole = storage.query(
            WholeRow,
            "WITH readings AS MATERIALIZED (SELECT path, version FROM builds " ++
                "JOIN named USING (build) JOIN files USING (path, text_hash, made_by, zig) " ++
                "WHERE builds.id = ?1), " ++
                "numbers AS MATERIALIZED (SELECT name, number FROM readings " ++
                "JOIN facts USING (version) WHERE path = ':operations'), " ++
                "used AS MATERIALIZED (SELECT kind, lifecycle, how, action, name FROM readings " ++
                "JOIN facts USING (version) WHERE path <> ':operations' " ++
                "AND kind NOT IN (9, 10, 64, 65, 66, 67, 68)) " ++
                "SELECT (SELECT count(*) FROM numbers) AS actions, " ++
                "(SELECT coalesce(max(number), 0) FROM numbers) AS number_last, " ++
                "(SELECT count(DISTINCT name) FROM numbers) AS names, " ++
                "(SELECT count(DISTINCT name) FROM used WHERE kind = 7 AND name <> 'ok') " ++
                "AS statuses, " ++
                "(SELECT count(*) FROM used WHERE action NOT IN (SELECT name FROM numbers)) " ++
                "AS unnumbered, " ++
                "(SELECT count(*) FROM used WHERE ((kind = 2 AND how = 4) " ++
                "OR (kind = 4 AND how = 2)) AND name IN (SELECT action FROM used " ++
                "WHERE kind = 1 AND lifecycle = 5)) AS workers_named, " ++
                "(SELECT count(*) FROM readings WHERE substr(path, 1, 6) = ':plan/' " ++
                "AND (substr(path, 7) NOT IN (SELECT path FROM readings) " ++
                "OR NOT EXISTS (SELECT 1 FROM facts WHERE facts.version = readings.version))) " ++
                "AS plans_loose",
            .{ctx.id},
        ),
        .lines = storage.query(
            LinesRow,
            "SELECT count(DISTINCT number) AS sets, coalesce(sum(section = 3), 0) AS writes, " ++
                "coalesce(sum(section = 4), 0) AS works, " ++
                "coalesce(sum(section = 8 AND piece = 0), 0) AS routes, " ++
                "coalesce(sum(section = 16 AND piece = 0), 0) AS handlers " ++
                "FROM builds JOIN build_lines USING (build) JOIN lines USING (lines_hash) " ++
                "WHERE builds.id = ?1 AND number <> -1",
            .{ctx.id},
        ),
        // A part of the build read it, so it is one that can be read.
        .options = storage.query(
            OptionsRow,
            "SELECT part_bytes AS text FROM builds JOIN parts_made USING (build) " ++
                "JOIN named USING (build) JOIN texts USING (text_hash) " ++
                "JOIN pieces ON pieces.build = texts.build " ++
                "AND pieces.text_hash = texts.text_hash AND pieces.part = 0 " ++
                "WHERE builds.id = ?1 AND path = ':options' AND parts_made.part = 0",
            .{ctx.id},
        ),
        .held = storage.query(
            HeldRow,
            "SELECT (SELECT count(*) FROM build_lines WHERE build_lines.build = held.build " ++
                "AND number <> -1) AS sets, " ++
                "(SELECT count(*) FROM build_lines AS theirs JOIN build_lines AS ours " ++
                "USING (number, lines_hash) WHERE theirs.build = held.build " ++
                "AND ours.build = (SELECT build FROM builds WHERE id = ?1)) AS same, " ++
                "(SELECT lines_hash FROM build_lines WHERE build_lines.build = held.build " ++
                "AND number = -1) AS lines_hash FROM builds AS held " ++
                "WHERE held.id = ?2 AND held.sealed = 1",
            .{ ctx.id, ctx.data.held },
        ),
    };
}

// [handle] .seal_build
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    build_check(&build);
    // An id is written as a hash is.
    if (ctx.data.held) |id| if (!limits.hash_valid(id)) return .{ .status = .malformed };
    // The same request again, whose answer was lost. What it asked for holds,
    // and no action takes a row away.
    if (build.sealed) {
        assert(build.named == build.files);
        assert(build.unread == 0);
        return .{ .status = .exists };
    }
    // A build begun before this Kissly was put in the other's place.
    if (build.made_by != facts.made_by()) return .{ .status = .made_by_other };
    // Rule 8: a build ends with everything it said it has, named and read.
    if (build.named < build.files) return .{ .status = .names_short };
    if (build.named_plans < build.plans) return .{ .status = .names_short };
    if (build.named_apart < 2) return .{ .status = .names_short };
    if (build.unread > 0) return .{ .status = .files_missing };
    // And with the lines of every action and of every status.
    const whole = ctx.prefetched.whole.?; // Counts have a row, of none too.
    const done = ctx.prefetched.done orelse return .{ .status = .parts_missing };
    assert(done.made_to <= whole.actions);
    assert(done.statuses_to <= whole.statuses);
    if (done.made_to < whole.actions) return .{ .status = .parts_missing };
    if (done.statuses_to < whole.statuses) return .{ .status = .parts_missing };
    // Rule 9: a build that can have no files is not sealed. Each action was
    // asked by itself when its lines were made.
    if (whole.plans_loose > 0) return .{ .status = .input_damaged };
    if (whole.names < whole.actions) return .{ .status = .not_emittable };
    if (whole.unnumbered > 0) return .{ .status = .not_emittable };
    // Its own part was told that it is named, and refused it.
    assert(whole.workers_named == 0);

    // Emptied when the action ends. What is made in it follows from a row or
    // two.
    var memory = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer memory.deinit();

    const own = lines_own(memory.allocator(), &ctx.prefetched, &whole, &done) catch |err|
        switch (err) {
            error.OutOfMemory => @panic("no memory for the lines of a build"),
        };
    assert(own.written.lines.len == 1);
    db.execute(lines_insert, .{own.written.lines[0]}, .{ .rows = .any });
    db.execute(
        "INSERT INTO build_lines (build, number, lines_hash) SELECT build, -1, ?2 " ++
            "FROM builds WHERE id = ?1 AND sealed = 0",
        .{ ctx.id, @as([]const u8, &own.hash) },
        .{ .rows = 1 },
    );
    // Rule 2: the one row that is ever changed, once and from 0 to 1. It is
    // the last write of a build: every action that writes asks for 0.
    db.execute(
        "UPDATE builds SET sealed = 1 WHERE id = ?1 AND sealed = 0",
        .{ctx.id},
        .{ .rows = 1 },
    );
    // Said of what was made, whatever the caller thinks has changed. It is
    // `ok` said with more: a render is given no more than a status.
    if (is_held(&ctx.prefetched, &own.hash)) return .{ .status = .ok_held, .keep = true };
    return .{ .status = .ok };
}

// A list of `[hash, [[section, place, piece, text], ...]]`.
const lines_insert =
    "INSERT INTO lines (lines_hash, section, place, piece, text) " ++
    "SELECT lines_of.value->>0, row.value->>0, row.value->>1, row.value->>2, row.value->>3 " ++
    "FROM json_each(?1) AS lines_of, json_each(lines_of.value, '$[1]') AS row " ++
    "WHERE NOT EXISTS (SELECT 1 FROM lines WHERE lines.lines_hash = lines_of.value->>0 " ++
    "AND lines.section = row.value->>0 AND lines.place = row.value->>1 " ++
    "AND lines.piece = row.value->>2)";

/// What `start_build` and `name_files` let in.
fn build_check(build: *const BuildRow) void {
    assert(build.build > 0);
    assert(build.named <= build.files);
    assert(build.named_plans <= build.plans);
    assert(build.named_apart <= 2);
    assert(build.unread <= build.named + build.named_plans + 1);
}

/// The lines that are of no one action. Each of their numbers is counted of
/// what the parts left.
fn lines_own(
    arena: std.mem.Allocator,
    rows: *const Prefetch,
    whole: *const WholeRow,
    done: *const DoneRow,
) error{OutOfMemory}!struct { hash: [32]u8, written: lines.Written } {
    const made = rows.lines.?;
    // Each action has lines, and each has one in either arm.
    assert(made.sets >= whole.actions);
    assert(made.writes < whole.actions);
    assert(made.works < whole.actions);
    assert(made.handlers < whole.actions);
    assert(whole.actions > 0);
    assert(whole.number_last >= whole.actions - 1);
    assert(whole.number_last <= limits.operations_max);
    assert(whole.statuses + emit.statuses_framework.len <= limits.statuses_max);
    // The parts read the same text.
    const options = files_made.options_read(arena, rows.options.?.text.bytes) catch |err|
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InputDamaged => unreachable,
        };
    const own = try lines.lines_of_build(arena, &.{
        .body_max = options.body_max,
        .number_last = @intCast(whole.number_last),
        .writes = made.writes > 0,
        .works = made.works > 0,
        .routes = made.routes,
        .handlers = made.handlers,
        .checksum = done.checksum,
    });
    var writes = lines.Writes.init(arena);
    const added = try writes.add(lines.number_build, null, &own);
    assert(added); // It has the same few lines whatever the project.
    return .{ .hash = own.hash, .written = try writes.end() };
}

/// Whether the build has the lines of the one the caller holds, and no other.
/// With none held, or one that is not sealed, there is no row.
fn is_held(rows: *const Prefetch, hash: []const u8) bool {
    const held = rows.held orelse return false;
    assert(held.same <= held.sets);
    // That it has as many follows from the two below, as far as a checksum of
    // the numbers says which they are.
    if (held.sets != rows.lines.?.sets) return false;
    return held.same == held.sets and std.mem.eql(u8, held.lines_hash, hash);
}

// [render] .seal_build
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .ok_held => "<p id=\"answer\">ok_held</p>",
        .exists => "<p id=\"answer\">exists</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .malformed => "<p id=\"answer\">malformed</p>",
        .made_by_other => "<p id=\"answer\">made_by_other</p>",
        .names_short => "<p id=\"answer\">names_short</p>",
        .files_missing => "<p id=\"answer\">files_missing</p>",
        .parts_missing => "<p id=\"answer\">parts_missing</p>",
        .input_damaged => "<p id=\"answer\">input_damaged</p>",
        .not_emittable => "<p id=\"answer\">not_emittable</p>",
    }, .{});
}
