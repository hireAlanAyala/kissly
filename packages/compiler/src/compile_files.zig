//! The lines of one action in the generated files of a build, made of its
//! readings (each file's facts, which number the action has, and what follows
//! from more than one file) and of one text, how the project is built. What a
//! caller can have wrong in them is an answer here. What holds of every build
//! is asserted.
//!
//! Only `std` and its neighbours are imported: `make_part` takes this file,
//! and so does what sends it the texts.

const std = @import("std");
const assert = std.debug.assert;

const emit = @import("compile_emit.zig");
const facts = @import("compile_facts.zig");
const limits = @import("limits.zig");
const lines = @import("compile_lines.zig");
const take = @import("compile_take.zig");

/// The text of `:options`, as JSON: what is in no source file and decides an
/// output. Where the project's Zig runs is the build's own (`builds.zig`).
pub const Options = struct {
    /// `body_max` of `.framework`. Null: the framework's own.
    body_max: ?u32,
    /// The folder the project file is written to, from the project's.
    folder: []const u8,
};

/// What of a project all its actions' lines follow from.
pub const Project = struct {
    zig: @FieldType(facts.Options, "zig"),
    options: Options,
    /// Of the text they are read from.
    options_hash: []const u8,
};

/// An action, with all that its lines follow from, and nothing of another.
pub const Action = struct {
    name: []const u8,
    number: u16,
    /// The number before its own that an action has, and not it alone follows.
    number_before: ?u16,
    /// Of every annotation of the project the first, by path and line, is one
    /// of its.
    first: bool,
    /// Whether a worker names it.
    submitted: bool,
    /// The numbers of what it names, in the order it does, null for what has
    /// none.
    named: []const ?u16,
    /// The files that have facts of it, sorted by path.
    sources: []const Source,
};

pub const Source = struct {
    path: []const u8,
    language: facts.Language,
    bytes: u32,
    text_hash: u128,
    /// The number of its reading.
    version: i64,
    /// Its facts that are of the action, in their order, and not what no
    /// emitter asks for (`kinds_unused`).
    rows: []const facts.Row,
    plan: ?Plan,
};

/// What follows from more than one file, of a file that has any: its reading's
/// number, and of its facts (`facts.plan_apart`) those of the action.
pub const Plan = struct { version: i64, rows: []const facts.Row };

/// The facts that are of no action, or that nothing of a generated file follows
/// from. None of another kind is under one of these.
pub const kinds_unused = [_]facts.Kind{
    .import, .use, .table, .column, .constraint, .index, .migration,
};

pub const Made = union(enum) {
    made: struct { made_of: []const u8, lines: lines.Lines },
    /// A plan is not what it is to be.
    input_damaged,
    not_emittable: emit.Unemittable,
};

/// The lines of one action, or why it has none. What holds of an action only
/// with all the others is asked when the build is sealed (`seal_build`):
/// here they are not at hand.
pub fn action_make(
    arena: std.mem.Allocator,
    project: *const Project,
    action: *const Action,
) error{OutOfMemory}!Made {
    const files = try arena.alloc(facts.File, action.sources.len);
    const paths = try arena.alloc([]const u8, action.sources.len);
    for (action.sources, files, paths) |*source, *file, *path| {
        file.* = file_of(arena, source) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InputDamaged => return .input_damaged,
        };
        path.* = source.path;
    }
    facts.files_check(files);
    var scan = try take.scan_of_project(arena, &.{
        .files = files,
        .registry = &.{},
        .options = .{
            .body_max = project.options.body_max,
            .zig = project.zig,
            .development = false,
        },
    }, paths);
    // Whoever says them counts them as they are taken here.
    assert(scan.targets.len == action.named.len);
    scan.registry = try registry_of(arena, action, scan.targets);
    if (action.submitted) scan.targets = try std.mem.concat(arena, @TypeOf(scan.targets[0]), &.{
        scan.targets,
        // By a worker that is not here: no action has such a name.
        &.{.{ .worker = ":other", .operation = action.name, .failure = true, .site = .{
            .start = 0,
            .end = 0,
        } }},
    });
    // `/` is the project's folder: no path of a build climbs out of it
    // (`limits.path_valid`).
    const folder: emit.Folder = .{ .path = project.options.folder, .root = "/" };
    const input = switch (try emit.input_of_scan(arena, &scan, folder)) {
        .input => |input| input,
        .refused => |why| return .{ .not_emittable = why },
    };
    return .{
        .made = .{
            .made_of = try made_of(arena, project, action),
            .lines = try lines.lines_of_action(arena, &.{
                .input = &input,
                .index = for (input.registry, 0..) |*entry, index| {
                    if (entry.value == action.number) break index;
                } else unreachable, // `registry_of`.
                .number_before = action.number_before,
                .first = if (action.first) lines.annotation_first(input.annotations).? else null,
            }),
        },
    };
}

/// What it follows from. Nobody makes it again when it is found by this.
fn made_of(
    arena: std.mem.Allocator,
    project: *const Project,
    action: *const Action,
) error{OutOfMemory}![]const u8 {
    const versions = try arena.alloc(i64, action.sources.len);
    const plans = try arena.alloc(?i64, action.sources.len);
    for (action.sources, versions, plans) |*source, *version, *plan| {
        version.* = source.version;
        plan.* = if (source.plan) |*of| of.version else null;
    }
    const all: lines.MadeOf = .{
        .made_by = facts.made_by(),
        .zig = project.zig,
        .options = project.options_hash,
        .name = action.name,
        .number = action.number,
        .number_before = action.number_before,
        .first = action.first,
        .submitted = action.submitted,
        .named = action.named,
        .versions = versions,
        .plans = plans,
    };
    return all.text(arena);
}

/// The project's first, the action, and what it names: as much of the registry
/// as its lines follow from. What it names and has no number is left out, and
/// then it is refused.
fn registry_of(
    arena: std.mem.Allocator,
    action: *const Action,
    targets: []const @import("compile_scan.zig").WorkerTarget,
) error{OutOfMemory}![]const facts.Numbered {
    var registry = std.ArrayList(facts.Numbered).init(arena);
    try registry.append(.{ .name = action.name, .value = action.number });
    if (action.number != 0) try registry.append(.{ .name = "root", .value = 0 });
    for (targets, action.named) |*target, number| {
        for (registry.items) |*entry| {
            if (std.mem.eql(u8, entry.name, target.operation)) break;
        } else try registry.append(.{
            .name = target.operation,
            .value = number orelse continue,
        });
    }
    std.mem.sort(facts.Numbered, registry.items, {}, struct {
        fn less(_: void, a: facts.Numbered, b: facts.Numbered) bool {
            return a.value < b.value;
        }
    }.less);
    return registry.items;
}

/// A file with the facts of one action, its plan's after its own.
fn file_of(arena: std.mem.Allocator, source: *const Source) InputError!facts.File {
    // `save_file` let in only a list in which what is under a fact is of the
    // same action.
    const own = try facts_of(arena, source.rows, null);
    assert(facts.facts_own(own).len == own.len);
    var all = own;
    const plan_rows: []const facts.Row = if (source.plan) |*plan| plan.rows else &.{};
    if (plan_rows.len > 0) {
        const plan = try facts_of(arena, plan_rows, source.rows);
        all = facts.plan_join(arena, own, plan) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FactsDamaged => return error.InputDamaged,
        };
        // What it says of places in the file is of this one's.
        for (all[own.len..]) |*fact| if (fact.end > source.bytes) return error.InputDamaged;
        if (!take.takeable(all)) return error.InputDamaged;
        assert(facts.facts_own(all).len == own.len);
    }
    return .{
        .path = source.path,
        .language = source.language,
        .bytes = source.bytes,
        .text_hash = source.text_hash,
        .made_by = facts.made_by(),
        .facts = all,
    };
}

/// The facts of these rows, which are some of a reading's: each that another is
/// under is among them. Of a plan, whose place is a function of its file's, it
/// is that function's place in `own`.
fn facts_of(
    arena: std.mem.Allocator,
    rows: []const facts.Row,
    own: ?[]const facts.Row,
) InputError![]const facts.Fact {
    const moved = try arena.dupe(facts.Row, rows);
    for (rows, moved, 0..) |*row, *to, place| {
        if (place > 0) assert(row.seq > rows[place - 1].seq);
        to.seq = @intCast(place);
        // A plan's may be under one of another action: nobody asked until now.
        if (row.under) |under| to.under = place_of(rows[0..place], under) orelse
            return error.InputDamaged;
        if (row.kind != @intFromEnum(facts.Kind.plan)) continue;
        to.number = place_of(own.?, row.number) orelse return error.InputDamaged;
    }
    return facts.facts_of_rows(arena, moved);
}

fn place_of(rows: []const facts.Row, seq: i64) ?u32 {
    return for (rows, 0..) |*row, place| {
        if (row.seq == seq) break @intCast(place);
    } else null;
}

const InputError = error{ OutOfMemory, InputDamaged };

pub fn options_read(arena: std.mem.Allocator, text: []const u8) InputError!Options {
    const options = std.json.parseFromSliceLeaky(Options, arena, text, .{}) catch |err|
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InputDamaged,
        };
    if (!limits.path_valid(options.folder)) return error.InputDamaged;
    return options;
}

/// The facts of `:operations`, of the text `operations.json` holds: in the
/// order of the numbers. What the numbers and the names must be is asked of
/// them as a whole (`emit.emittable`).
pub fn operations_read(
    arena: std.mem.Allocator,
    text: []const u8,
) InputError![]const facts.Fact {
    const json = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{
        .duplicate_field_behavior = .@"error",
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InputDamaged,
    };
    if (json != .object) return error.InputDamaged;
    const list = try arena.alloc(facts.Fact, json.object.count());
    for (list, json.object.keys(), json.object.values()) |*fact, name, value| {
        if (value != .integer) return error.InputDamaged;
        if (name.len == 0) return error.InputDamaged;
        fact.* = facts.numbered_fact(facts.place_none, .{
            .name = name,
            .value = std.math.cast(u16, value.integer) orelse return error.InputDamaged,
        });
    }
    std.mem.sort(facts.Fact, list, {}, struct {
        fn less(_: void, a: facts.Fact, b: facts.Fact) bool {
            return a.number < b.number;
        }
    }.less);
    return list;
}
