//! The lines of a build's actions are made in parts, and this makes one: the
//! next actions in the order of their numbers, as many whole ones as there is
//! room for, and after the last of them the statuses. An action that is made
//! of the same as one of an earlier build has its lines already, and none of
//! its facts is read. When every part is made the build can be sealed
//! (`seal_build`), which asks what holds of the actions together.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const emit = @import("compile_emit.zig");
const facts = @import("compile_facts.zig");
const files_made = @import("compile_files.zig");
const limits = @import("limits.zig");
const lines = @import("compile_lines.zig");

pub const Status = enum {
    /// Every part is made.
    ok,
    /// This one is, and another is to be.
    more,
    build_unknown,
    build_sealed,
    /// The parts are made in their order, and none after the last.
    part_other,
    made_by_other,
    names_short,
    files_missing,
    inputs_missing,
    input_damaged,
    not_emittable,
    action_too_large,
};

const BuildRow = struct {
    made_by: i64,
    zig: u8,
    files: u32,
    plans: u32,
    sealed: bool,
    named: u32,
    named_plans: u32,
    /// Whether it named the numbers of its actions, and its options.
    named_apart: u32,
    /// Of what the build named, what nobody has read as it reads it.
    unread: u32,
    /// The numbers, and the project's own statuses.
    actions: u32,
    statuses: u32,
    /// The parts that are made.
    parts: u32,
    options_hash: ?[]const u8,
};
/// How far the parts that are made have come: the last's row.
const DoneRow = struct { made_to: u32, checksum: u32, statuses_to: u32 };
/// The text of `:options`, which was hashed when it came, or null for one that
/// is too long to be any.
const OptionsRow = struct { bytes: u32, text: ?t.Blob };
/// The next actions. The first is here whatever room it takes, and without
/// its two texts when that is too much.
const ActionRow = struct {
    /// Its place among the numbers.
    seq: u32,
    number: i64,
    name: []const u8,
    number_before: ?i64,
    first: bool,
    submitted: bool,
    /// A list of numbers, as JSON.
    named: []const u8,
    made_of: []const u8,
    lines_hash: ?[]const u8,
    /// The room that this one takes, and all before it.
    bytes: i64,
};
/// A file that has facts of an action whose lines are to be made.
const SourceRow = struct {
    seq: u32,
    path: []const u8,
    version: i64,
    language: u8,
    bytes: u32,
    text_hash: []const u8,
    plan: ?i64,
    plan_text_hash: ?[]const u8,
    plan_facts_hash: ?[]const u8,
};
const StatusRow = struct { name: []const u8 };

pub const Prefetch = struct {
    build: ?BuildRow,
    done: ?DoneRow,
    options: ?OptionsRow,
    actions: []const ActionRow,
    sources: []const SourceRow,
    /// Of each action's sources in turn, its own facts and then its plan's.
    facts: []const facts.Row,
    /// Those after the last that has its line.
    statuses: []const StatusRow,
};
/// Which part, from 0. Each request says it: one whose answer was lost is asked
/// again, and answered as it was.
pub const Data = struct { part: u32 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

comptime {
    // The numbers in the SQL below, and its LIMITs.
    assert(limits.part_bytes_max == 150_000);
    assert(limits.part_statuses_max == 200);
    assert(limits.options_bytes_max == 4096);
    assert(limits.part_actions_max == 100);
    assert(emit.statuses_framework.len == 1);
    assert(std.mem.eql(u8, emit.statuses_framework[0], "ok"));
    // A fact's numbers are eleven and its texts three: 9 bytes and 3.
    assert(11 * 9 + 3 * 3 == 108);
    assert(limits.part_bytes_max / 108 == 1388);
    // A source's, beside its path, of two readings and with one fact.
    assert(5 * 9 + 5 * 3 + 3 * 32 < 250);
    assert(limits.part_bytes_max / (250 + 108) == 418);
    for (files_made.kinds_unused, [_]u8{ 9, 10, 64, 65, 66, 67, 68 }) |kind, number| {
        assert(@intFromEnum(kind) == number);
    }
    assert(@intFromEnum(facts.Kind.annotation) == 1);
    assert(@intFromEnum(facts.Kind.directive) == 2);
    assert(@intFromEnum(facts.Directive.What.failed) == 4);
    assert(@intFromEnum(facts.Kind.call) == 4);
    assert(@intFromEnum(facts.Call.What.action) == 2);
    assert(@intFromEnum(facts.Kind.status) == 7);
}

// [route] .make_part
// match POST /builds/:id/parts/:part
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const part = std.fmt.parseInt(u32, params.get("part") orelse return null, 10) catch
        return null;
    return t.Message.init(.make_part, params.get("id"), Data{ .part = part });
}

// What a part makes, in steps. Each is small, and has nothing when this part
// is not the next:
//
// - readings: what the build named, as it reads it;
// - sources: of these the files, each with its plan;
// - numbers: the actions, each with the number before its own;
// - next_up: the next of them that are not made, as many as a part looks at;
// - used: the facts that are of one of them, but for those no emitter asks for;
// - parts_of: by action and file, and the room they take;
// - named_by: the numbers of what each names;
// - begins: the action the manifest begins with;
// - texts_of: what each is made of;
// - taken: these with the room they take, each with all before it.
//
// No part reads what another's actions are made of: there are as many parts as
// the project is large, and each would read all of it.
const taken_sql =
    "WITH build AS MATERIALIZED (SELECT build, made_by, zig FROM builds " ++
    "WHERE id = ?1 AND sealed = 0 " ++
    "AND (SELECT count(*) FROM parts_made WHERE parts_made.build = builds.build) = ?2), " ++
    "readings AS MATERIALIZED (SELECT path, version FROM build JOIN named USING (build) " ++
    "JOIN files USING (path, text_hash, made_by, zig)), " ++
    "sources AS MATERIALIZED (SELECT readings.path, readings.version, plans.version AS plan " ++
    "FROM readings LEFT JOIN readings AS plans ON plans.path = ':plan/' || readings.path " ++
    "WHERE substr(readings.path, 1, 1) <> ':'), " ++
    "numbers AS MATERIALIZED (SELECT seq, name, number, " ++
    "lag(number) OVER (ORDER BY seq) AS number_before " ++
    "FROM readings JOIN facts USING (version) WHERE path = ':operations'), " ++
    "next_up AS MATERIALIZED (SELECT * FROM numbers WHERE seq >= " ++
    "(SELECT coalesce(max(made_to), 0) FROM parts_made JOIN build USING (build)) " ++
    "ORDER BY seq LIMIT 100), " ++
    "used AS MATERIALIZED (SELECT path, sources.version, plan, facts.seq, kind, how, action, " ++
    "facts.name, 108 + octet_length(action) + octet_length(facts.name) + octet_length(text) " ++
    "AS bytes FROM (SELECT DISTINCT name FROM next_up) AS of CROSS JOIN sources " ++
    "CROSS JOIN facts INDEXED BY facts_of_action " ++
    "ON facts.version IN (sources.version, plan) AND action = of.name " ++
    "WHERE kind NOT IN (9, 10, 64, 65, 66, 67, 68)), " ++
    "parts_of AS MATERIALIZED (SELECT action, path, version, plan, " ++
    "250 + octet_length(path) + sum(bytes) AS bytes FROM used GROUP BY action, path), " ++
    "named_by AS (SELECT action, json_group_array(number ORDER BY path, used.seq) AS named " ++
    "FROM used LEFT JOIN (SELECT name, min(number) AS number FROM numbers GROUP BY name) " ++
    "USING (name) WHERE (kind = 2 AND how = 4) OR (kind = 4 AND how = 2) GROUP BY action), " ++
    "made_from AS (SELECT action, sum(bytes) AS bytes, " ++
    "json_group_array(version ORDER BY path) AS versions, " ++
    "json_group_array(plan ORDER BY path) AS plans FROM parts_of GROUP BY action), " ++
    "begins AS MATERIALIZED (SELECT action FROM facts WHERE kind = 1 AND version = " ++
    "(SELECT version FROM sources WHERE EXISTS (SELECT 1 FROM facts " ++
    "WHERE facts.version = sources.version AND kind = 1) ORDER BY path LIMIT 1) " ++
    "ORDER BY line, seq LIMIT 1), " ++
    "filled AS MATERIALIZED (SELECT next_up.*, name IN (SELECT action FROM begins) AS first, " ++
    "EXISTS (SELECT 1 FROM sources CROSS JOIN facts INDEXED BY facts_of_kind " ++
    "ON facts.version IN (sources.version, plan) AND kind IN (2, 4) " ++
    "AND facts.name = next_up.name AND how = iif(kind = 2, 4, 2)) AS submitted, " ++
    "coalesce(named, '[]') AS named, " ++
    "coalesce(versions, '[]') AS versions, coalesce(plans, '[]') AS plans, " ++
    "coalesce(bytes, 0) AS bytes FROM next_up LEFT JOIN made_from ON made_from.action = name " ++
    "LEFT JOIN named_by ON named_by.action = name), " ++
    "texts_of AS (SELECT filled.*, json_array(made_by, zig, " ++
    "(SELECT text_hash FROM named JOIN build USING (build) WHERE path = ':options'), " ++
    "name, number, number_before, first, submitted, json(named), json(versions), json(plans)) " ++
    "AS made_of FROM filled CROSS JOIN build), " ++
    "taken AS MATERIALIZED (SELECT texts_of.*, lines_hash, sum(100 + 2 * octet_length(name) " ++
    "+ 2 * octet_length(texts_of.made_of) + iif(lines_hash IS NULL, bytes, 0)) " ++
    "OVER (ORDER BY seq) AS room FROM texts_of LEFT JOIN made USING (made_of)) ";

// [prefetch] .make_part
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "WITH readings AS MATERIALIZED (SELECT files.version, files.path FROM builds " ++
                "JOIN named USING (build) JOIN files USING (path, text_hash, made_by, zig) " ++
                "WHERE builds.id = ?1) SELECT made_by, zig, files, plans, sealed, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND substr(path, 1, 1) <> ':') AS named, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND substr(path, 1, 6) = ':plan/') AS named_plans, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND path IN (':operations', ':options')) AS named_apart, " ++
                "(SELECT count(*) FROM named WHERE named.build = builds.build " ++
                "AND path <> ':options' AND path NOT IN (SELECT path FROM readings)) AS unread, " ++
                "(SELECT count(*) FROM readings JOIN facts USING (version) " ++
                "WHERE path = ':operations') AS actions, " ++
                "(SELECT count(DISTINCT name) FROM readings JOIN facts USING (version) " ++
                "WHERE kind = 7 AND name <> 'ok') AS statuses, " ++
                "(SELECT count(*) FROM parts_made WHERE parts_made.build = builds.build) " ++
                "AS parts, " ++
                "(SELECT text_hash FROM named WHERE named.build = builds.build " ++
                "AND path = ':options') AS options_hash FROM builds WHERE id = ?1",
            .{ctx.id},
        ),
        .done = storage.query(
            DoneRow,
            "SELECT made_to, checksum, statuses_to FROM builds JOIN parts_made USING (build) " ++
                "WHERE id = ?1 ORDER BY part DESC LIMIT 1",
            .{ctx.id},
        ),
        .options = storage.query(
            OptionsRow,
            "SELECT texts.bytes, iif(texts.bytes <= 4096, part_bytes, NULL) AS text " ++
                "FROM builds JOIN named USING (build) JOIN texts USING (text_hash) " ++
                "JOIN pieces ON pieces.build = texts.build " ++
                "AND pieces.text_hash = texts.text_hash AND part = 0 " ++
                "WHERE builds.id = ?1 AND path = ':options'",
            .{ctx.id},
        ),
        .actions = storage.query_all(
            ActionRow,
            100,
            taken_sql ++ "SELECT seq, number, iif(room <= 150000, name, '') AS name, " ++
                "number_before, first, submitted, iif(room <= 150000, named, '') AS named, " ++
                "iif(room <= 150000, made_of, '') AS made_of, lines_hash, room AS bytes " ++
                "FROM taken WHERE room <= 150000 OR seq = (SELECT min(seq) FROM taken) " ++
                "ORDER BY seq LIMIT 100",
            .{ ctx.id, ctx.data.part },
        ),
        .sources = storage.query_all(
            SourceRow,
            418,
            taken_sql ++ "SELECT taken.seq, parts_of.path, parts_of.version, files.language, " ++
                "files.bytes, files.text_hash, parts_of.plan, " ++
                "plans.text_hash AS plan_text_hash, plans.facts_hash AS plan_facts_hash " ++
                "FROM taken JOIN parts_of ON parts_of.action = taken.name " ++
                "JOIN files USING (version) LEFT JOIN files AS plans ON plans.version = plan " ++
                "WHERE room <= 150000 AND lines_hash IS NULL " ++
                "ORDER BY taken.seq, parts_of.path LIMIT 418",
            .{ ctx.id, ctx.data.part },
        ),
        .facts = storage.query_all(
            facts.Row,
            1388,
            taken_sql ++ "SELECT facts.version, facts.seq, kind, lifecycle, how, flags, under, " ++
                "start, \"end\", line, facts.number, facts.action, facts.name, text " ++
                "FROM taken CROSS JOIN parts_of ON parts_of.action = taken.name " ++
                "CROSS JOIN facts INDEXED BY facts_of_action " ++
                "ON facts.version IN (parts_of.version, parts_of.plan) " ++
                "AND facts.action = taken.name " ++
                "WHERE room <= 150000 AND lines_hash IS NULL " ++
                "AND kind NOT IN (9, 10, 64, 65, 66, 67, 68) " ++
                "ORDER BY taken.seq, path, facts.version <> parts_of.version, facts.seq LIMIT 1388",
            .{ ctx.id, ctx.data.part },
        ),
        .statuses = storage.query_all(
            StatusRow,
            200,
            "SELECT DISTINCT facts.name FROM builds JOIN named USING (build) " ++
                "JOIN files USING (path, text_hash, made_by, zig) JOIN facts USING (version) " ++
                "WHERE builds.id = ?1 AND kind = 7 AND facts.name <> 'ok' ORDER BY facts.name " ++
                "LIMIT 200 OFFSET (SELECT coalesce(max(statuses_to), 0) FROM builds " ++
                "JOIN parts_made USING (build) WHERE id = ?1)",
            .{ctx.id},
        ),
    };
}

// [handle] .make_part
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const build = ctx.prefetched.build orelse return .{ .status = .build_unknown };
    const none: DoneRow = .{ .made_to = 0, .checksum = 0, .statuses_to = 0 };
    const done = ctx.prefetched.done orelse none;
    build_check(&build, &done);
    const whole = build.parts > 0 and is_whole(&build, &done);
    // The same request again, whose answer was lost: no row is ever taken away.
    if (ctx.data.part < build.parts) {
        const last = ctx.data.part == build.parts - 1;
        return .{ .status = if (last and whole) .ok else .more };
    }
    if (build.sealed) return .{ .status = .build_sealed };
    if (ctx.data.part > build.parts or whole) return .{ .status = .part_other };
    // A build begun before this Kissly was put in the other's place.
    if (build.made_by != facts.made_by()) return .{ .status = .made_by_other };
    // Rule 8: no line is made before all that it may follow from is here. What
    // is named then can be no more, so the seal finds it as it is now.
    if (build.named < build.files) return .{ .status = .names_short };
    if (build.named_plans < build.plans) return .{ .status = .names_short };
    if (build.named_apart < 2) return .{ .status = .names_short };
    if (build.unread > 0) return .{ .status = .files_missing };

    // Emptied when the action ends. What is made in it follows from rows of at
    // most 220,000 bytes.
    var memory = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer memory.deinit();

    const made = part_make(memory.allocator(), &build, &done, &ctx) catch |err| switch (err) {
        error.OutOfMemory => @panic("no memory for the lines of a part"),
    };
    const part = switch (made) {
        .part => |part| part,
        .inputs_missing => return .{ .status = .inputs_missing },
        .input_damaged => return .{ .status = .input_damaged },
        .not_emittable => return .{ .status = .not_emittable },
        .action_too_large => return .{ .status = .action_too_large },
    };
    // Lines that are there are the ones a build has: their name is their hash.
    for (part.written.lines) |list| db.execute(lines_insert, .{list}, .{ .rows = .any });
    // Rule 10: where one is there with other lines, its key is: the action
    // fails.
    for (part.written.made) |list| db.execute(made_insert, .{list}, .{ .rows = .any });
    db.execute(
        build_lines_insert,
        .{ ctx.id, part.written.build.? },
        .{ .rows = part.written.count },
    );
    db.execute(
        "INSERT INTO parts_made (build, part, made_to, checksum, statuses_to) SELECT " ++
            "build, ?2, ?3, ?4, ?5 FROM builds WHERE id = ?1 AND sealed = 0",
        .{ ctx.id, ctx.data.part, part.done.made_to, part.done.checksum, part.done.statuses_to },
        .{ .rows = 1 },
    );
    if (is_whole(&build, &part.done)) return .{ .status = .ok };
    return .{ .status = .more, .keep = true };
}

// A list of `[hash, [[section, place, piece, text], ...]]`.
const lines_insert =
    "INSERT INTO lines (lines_hash, section, place, piece, text) " ++
    "SELECT lines_of.value->>0, row.value->>0, row.value->>1, row.value->>2, row.value->>3 " ++
    "FROM json_each(?1) AS lines_of, json_each(lines_of.value, '$[1]') AS row " ++
    "WHERE NOT EXISTS (SELECT 1 FROM lines WHERE lines.lines_hash = lines_of.value->>0 " ++
    "AND lines.section = row.value->>0 AND lines.place = row.value->>1 " ++
    "AND lines.piece = row.value->>2)";

const made_insert =
    "INSERT INTO made (made_of, action, lines_hash) " ++
    "SELECT value->>0, value->>1, value->>2 FROM json_each(?1)";

const build_lines_insert =
    "INSERT INTO build_lines (build, number, lines_hash) " ++
    "SELECT builds.build, value->>0, value->>1 FROM builds, json_each(?2) " ++
    "WHERE builds.id = ?1 AND builds.sealed = 0";

/// What `start_build` and `name_files` let in, and what the parts before left.
fn build_check(build: *const BuildRow, done: *const DoneRow) void {
    assert(build.zig >= 1);
    assert(build.zig <= 2);
    assert(build.named <= build.files);
    assert(build.named_plans <= build.plans);
    assert(build.named_apart <= 2);
    assert(build.unread <= build.named + build.named_plans + 1);
    assert(done.made_to <= build.actions);
    assert(done.statuses_to <= build.statuses);
    // The statuses are after the actions.
    if (done.made_to < build.actions) assert(done.statuses_to == 0);
    if (build.parts == 0) assert(done.made_to == 0);
    if (build.parts > 0) assert(done.made_to > 0);
}

fn is_whole(build: *const BuildRow, done: *const DoneRow) bool {
    return done.made_to == build.actions and done.statuses_to == build.statuses;
}

/// A part, or why an action, and with it the build, has no lines.
const Made = union(enum) {
    part: struct { written: lines.Written, done: DoneRow },
    inputs_missing,
    input_damaged,
    not_emittable,
    action_too_large,
};

fn part_make(
    arena: std.mem.Allocator,
    build: *const BuildRow,
    before: *const DoneRow,
    ctx: *const Context,
) error{OutOfMemory}!Made {
    const rows = &ctx.prefetched;
    // With no number there is no `root`.
    if (build.actions == 0) return .not_emittable;
    if (build.statuses + emit.statuses_framework.len > limits.statuses_max) {
        return .not_emittable;
    }
    const row = rows.options orelse return .inputs_missing;
    const text = row.text orelse return .input_damaged;
    // It is of one piece, which was hashed (rule 7).
    assert(text.bytes.len == row.bytes);
    const options = files_made.options_read(arena, text.bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InputDamaged => return .input_damaged,
    };
    const project: files_made.Project = .{
        .zig = if (build.zig == 1) .server else .process,
        .options = options,
        .options_hash = build.options_hash.?,
    };
    var writes = lines.Writes.init(arena);
    var done = before.*;
    var taking: Taking = .{ .sources = rows.sources, .facts = rows.facts };
    const room = for (rows.actions, 0..) |*action, index| {
        assert(action.seq == before.made_to + index);
        if (action.bytes > limits.part_bytes_max) {
            assert(index == 0);
            return .action_too_large;
        }
        if (!number_follows(action)) return .not_emittable;
        const room = switch (try action_add(arena, &writes, &project, action, &taking)) {
            .input_damaged => return .input_damaged,
            .not_emittable => return .not_emittable,
            .added => true,
            .no_room => false,
        };
        // Alone it has no room either, in no part.
        if (!room and index == 0) return .action_too_large;
        if (!room) break false;
        done.made_to += 1;
        done.checksum = emit.registry_checksum_add(
            done.checksum,
            @intCast(action.number),
            action.name,
        );
    } else room: {
        assert(taking.sources.len == 0);
        assert(taking.facts.len == 0);
        break :room true;
    };
    if (room and done.made_to == build.actions and rows.statuses.len > 0) {
        const count: u32 = @intCast(rows.statuses.len);
        const names = try arena.alloc([]const u8, count);
        for (rows.statuses, names) |*status, *name| name.* = status.name;
        const ahead = emit.statuses_framework.len + done.statuses_to;
        const list = try lines.lines_of_statuses(arena, @intCast(ahead), names);
        if (try writes.add(lines.number_statuses(done.statuses_to), null, &list)) {
            done.statuses_to += count;
        }
    }
    // Each part makes some of the whole, so they end.
    assert(writes.count > 0);
    return .{ .part = .{ .written = try writes.end(), .done = done } };
}

/// Whether its number is after the one before it, and the first is 0.
fn number_follows(action: *const ActionRow) bool {
    const before = action.number_before orelse {
        assert(action.seq == 0);
        return action.number == 0;
    };
    return action.number > before;
}

/// The rows that are not taken yet, each action's in turn.
const Taking = struct {
    sources: []const SourceRow,
    facts: []const facts.Row,

    /// An action's of one reading. The next action's may be of the same one,
    /// and where the numbers name an action twice they are the same again.
    fn facts_next(taking: *Taking, name: []const u8, version: i64) []const facts.Row {
        const rows = taking.facts;
        var count: usize = 0;
        while (count < rows.len) : (count += 1) {
            const row = &rows[count];
            if (row.version != version) break;
            if (!std.mem.eql(u8, row.action, name)) break;
            if (count > 0 and row.seq <= rows[count - 1].seq) break;
        }
        taking.facts = rows[count..];
        return rows[0..count];
    }
};

fn action_add(
    arena: std.mem.Allocator,
    writes: *lines.Writes,
    project: *const files_made.Project,
    action: *const ActionRow,
    taking: *Taking,
) error{OutOfMemory}!enum { added, no_room, input_damaged, not_emittable } {
    if (action.lines_hash) |hash| {
        return if (try writes.known_add(action.number, hash)) .added else .no_room;
    }
    const sources = try sources_of(arena, action, taking) orelse return .input_damaged;
    const named = std.json.parseFromSliceLeaky([]const ?u16, arena, action.named, .{}) catch
        unreachable; // The query made it.
    const made = switch (try files_made.action_make(arena, project, &.{
        .name = action.name,
        .number = @intCast(action.number),
        .number_before = if (action.number_before) |before| @intCast(before) else null,
        .first = action.first,
        .submitted = action.submitted,
        .named = named,
        .sources = sources,
    })) {
        .made => |made| made,
        .input_damaged => return .input_damaged,
        .not_emittable => return .not_emittable,
    };
    // Two ways to one text: what is found by the query's is what was made of
    // these rows.
    assert(std.mem.eql(u8, made.made_of, action.made_of));
    assert(made.made_of.len <= limits.made_of_bytes_max);
    const added = try writes.add(action.number, made.made_of, &made.lines);
    return if (added) .added else .no_room;
}

/// The files with facts of the action. Null when a plan is of another source
/// than the one the build reads: a plan's text says which it is of.
fn sources_of(
    arena: std.mem.Allocator,
    action: *const ActionRow,
    taking: *Taking,
) error{OutOfMemory}!?[]const files_made.Source {
    var sources = std.ArrayList(files_made.Source).init(arena);
    while (taking.sources.len > 0 and taking.sources[0].seq == action.seq) {
        const row = &taking.sources[0];
        taking.sources = taking.sources[1..];
        const own = taking.facts_next(action.name, row.version);
        const plan: ?files_made.Plan = if (row.plan) |version| plan: {
            var buffer: [limits.reading_text_max]u8 = undefined;
            const text = limits.reading_text(&buffer, row.text_hash, row.plan_facts_hash.?);
            if (!std.mem.eql(u8, &limits.hash_of(text), row.plan_text_hash.?)) return null;
            break :plan .{ .version = version, .rows = taking.facts_next(action.name, version) };
        } else null;
        try sources.append(.{
            .path = row.path,
            .language = @enumFromInt(row.language),
            .bytes = row.bytes,
            .text_hash = std.fmt.parseInt(u128, row.text_hash, 16) catch unreachable,
            .version = row.version,
            .rows = own,
            .plan = plan,
        });
    }
    return sources.items;
}

// [render] .make_part
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"answer\">ok</p>",
        .more => "<p id=\"answer\">more</p>",
        .build_unknown => "<p id=\"answer\">build_unknown</p>",
        .build_sealed => "<p id=\"answer\">build_sealed</p>",
        .part_other => "<p id=\"answer\">part_other</p>",
        .made_by_other => "<p id=\"answer\">made_by_other</p>",
        .names_short => "<p id=\"answer\">names_short</p>",
        .files_missing => "<p id=\"answer\">files_missing</p>",
        .inputs_missing => "<p id=\"answer\">inputs_missing</p>",
        .input_damaged => "<p id=\"answer\">input_damaged</p>",
        .not_emittable => "<p id=\"answer\">not_emittable</p>",
        .action_too_large => "<p id=\"answer\">action_too_large</p>",
    }, .{});
}
