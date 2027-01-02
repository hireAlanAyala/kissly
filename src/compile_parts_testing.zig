//! What the application's `make_part` and `seal_build` make of a build, for
//! tests that have no database: where the application asks its rows in SQL, a
//! plain loop is here. The lines themselves are made by the application's own
//! code, action by action, with no more at hand than it has there.
//!
//! Two that say the same in two ways, so each finds the other's mistake: the
//! handle of `make_part` holds its query to the same text that is made here
//! (`lines.MadeOf`), and the tests hold what is joined here to the scan's.

const std = @import("std");
const assert = std.debug.assert;

const compile = @import("compile");

const emit = compile.emit;
const facts = compile.facts;
const files = compile.files;
const limits = compile.limits;
const lines = compile.lines;

/// A plan as it is kept: the path of its file, and the number of its reading.
pub const Plan = struct { path: []const u8, facts: []const facts.Fact, version: i64 };

pub const Given = struct {
    /// Sorted by path, each with its own facts and no plan's.
    files: []const facts.File,
    /// The number of each file's reading.
    versions: []const i64,
    zig: @FieldType(facts.Options, "zig"),
    /// As `:operations` has them.
    operations: []const facts.Fact,
    /// The text of `:options`.
    options: []const u8,
    plans: []const Plan,
    /// How many statuses are given to a part.
    statuses_each: u32 = limits.part_statuses_max,
};

pub const Action = struct { number: i64, made_of: []const u8, lines: lines.Lines };

pub const Whole = struct {
    actions: []const Action,
    /// Of the actions, of the statuses, and the build's own, which are last.
    all: []const lines.Lines,
};

pub const Made = union(enum) { made: Whole, input_damaged, not_emittable, action_too_large };

/// The lines of a whole build, or why it has none.
pub fn whole_make(arena: std.mem.Allocator, given: *const Given) error{OutOfMemory}!Made {
    assert(given.files.len == given.versions.len);
    const options = files.options_read(arena, given.options) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InputDamaged => return .input_damaged,
    };
    const used = try Used.of(arena, given);
    const options_hash = limits.hash_of(given.options);
    const project: files.Project = .{
        .zig = given.zig,
        .options = options,
        .options_hash = try arena.dupe(u8, &options_hash),
    };
    if (given.operations.len == 0) return .not_emittable;
    if (used.statuses.len + emit.statuses_framework.len > limits.statuses_max) {
        return .not_emittable;
    }
    var all = std.ArrayList(lines.Lines).init(arena);
    const actions = try arena.alloc(Action, given.operations.len);
    var checksum: u32 = 0;
    var before: ?u16 = null;
    for (given.operations, actions) |*fact, *to| {
        const numbered = facts.numbered_of(fact);
        if (if (before) |number| numbered.value <= number else numbered.value != 0) {
            return .not_emittable;
        }
        switch (try action_make(arena, &project, &used, numbered, before)) {
            .made => |made| to.* = made,
            .input_damaged => return .input_damaged,
            .not_emittable => return .not_emittable,
            .action_too_large => return .action_too_large,
        }
        try all.append(to.lines);
        checksum = emit.registry_checksum_add(checksum, numbered.value, numbered.name);
        before = numbered.value;
    }
    var done: usize = 0;
    while (done < used.statuses.len) {
        const names = used.statuses[done..@min(done + given.statuses_each, used.statuses.len)];
        const ahead: u32 = @intCast(emit.statuses_framework.len + done);
        try all.append(try lines.lines_of_statuses(arena, ahead, names));
        done += names.len;
    }
    if (together_refused(given, &used)) |why| return why;
    try all.append(try lines.lines_of_build(arena, &.{
        .body_max = options.body_max,
        .number_last = before.?,
        .writes = count_of(all.items, .mutation_true) > 0,
        .works = count_of(all.items, .worker_true) > 0,
        .routes = count_of(all.items, .routes),
        .handlers = count_of(all.items, .handlers),
        .checksum = checksum,
    }));
    return .{ .made = .{ .actions = actions, .all = all.items } };
}

/// What the seal asks.
fn together_refused(given: *const Given, used: *const Used) ?Made {
    for (given.plans) |*plan| {
        if (plan.facts.len == 0) return .input_damaged;
        for (given.files) |*file| {
            if (std.mem.eql(u8, file.path, plan.path)) break;
        } else return .input_damaged;
    }
    for (given.operations, 0..) |*fact, index| {
        for (given.operations[0..index]) |*other| {
            if (std.mem.eql(u8, fact.name, other.name)) return .not_emittable;
        }
    }
    for (used.by_action.keys()) |name| {
        if (used.number_of(name) == null) return .not_emittable;
    }
    return null;
}

/// How many places of a section have a line.
pub fn count_of(all: []const lines.Lines, section: lines.Section) u32 {
    var count: u32 = 0;
    for (all) |*list| for (list.rows) |*row| {
        count += @intFromBool(row.section == section and row.piece == 0);
    };
    return count;
}

/// Of one file, the facts of one action: its own and its plan's.
const Part = struct { file: u32, own: RowList = .empty, plan: RowList = .empty };
const RowList = std.ArrayListUnmanaged(facts.Row);

/// Every fact that is of an action, by the action.
const Used = struct {
    given: *const Given,
    by_action: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(Part)) = .empty,
    /// By name, without the framework's own.
    statuses: []const []const u8 = &.{},
    /// The action of the manifest's first entry.
    first: ?[]const u8 = null,

    fn of(arena: std.mem.Allocator, given: *const Given) error{OutOfMemory}!Used {
        var used: Used = .{ .given = given };
        var names: std.StringArrayHashMapUnmanaged(void) = .empty;
        var first_line: u32 = std.math.maxInt(u32);
        for (given.files, given.versions, 0..) |*file, version, index| {
            // Files are in the order of their paths, so the first is of the
            // first that has an annotation.
            const first_there = used.first != null;
            for (file.facts, 0..) |*fact, seq| {
                if (is_unused(fact.kind)) continue;
                const part = try used.part_of(arena, fact.action, @intCast(index));
                try part.own.append(arena, facts.row_of_fact(fact, version, @intCast(seq)));
                if (fact.kind == .status) try names.put(arena, fact.name, {});
                if (fact.kind != .annotation or first_there) continue;
                if (fact.line >= first_line) continue;
                first_line = fact.line;
                used.first = fact.action;
            }
            const plan = plan_of(given, file.path) orelse continue;
            for (plan.facts, 0..) |*fact, seq| {
                if (is_unused(fact.kind)) continue;
                const part = try used.part_of(arena, fact.action, @intCast(index));
                try part.plan.append(arena, facts.row_of_fact(fact, plan.version, @intCast(seq)));
            }
        }
        for (emit.statuses_framework) |name| _ = names.swapRemove(name);
        std.mem.sort([]const u8, names.keys(), {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        used.statuses = names.keys();
        return used;
    }

    fn part_of(
        used: *Used,
        arena: std.mem.Allocator,
        action: []const u8,
        file: u32,
    ) error{OutOfMemory}!*Part {
        const parts = (try used.by_action.getOrPutValue(arena, action, .empty)).value_ptr;
        if (parts.items.len == 0 or parts.items[parts.items.len - 1].file != file) {
            try parts.append(arena, .{ .file = file });
        }
        return &parts.items[parts.items.len - 1];
    }

    /// Which of its file's own facts a row is of.
    fn fact_at(used: *const Used, part: *const Part, row: *const facts.Row) *const facts.Fact {
        return &used.given.files[part.file].facts[row.seq];
    }

    fn number_of(used: *const Used, name: []const u8) ?u16 {
        return for (used.given.operations) |*fact| {
            if (std.mem.eql(u8, fact.name, name)) break facts.numbered_of(fact).value;
        } else null;
    }

    fn is_submitted(used: *const Used, name: []const u8) bool {
        for (used.by_action.values()) |*parts| for (parts.items) |*part| {
            for (part.own.items) |*row| {
                const fact = used.fact_at(part, row);
                if (names_action(fact) and std.mem.eql(u8, fact.name, name)) return true;
            }
        };
        return false;
    }
};

fn plan_of(given: *const Given, path: []const u8) ?*const Plan {
    return for (given.plans) |*plan| {
        if (std.mem.eql(u8, plan.path, path)) break plan;
    } else null;
}

fn is_unused(kind: facts.Kind) bool {
    return std.mem.indexOfScalar(facts.Kind, &files.kinds_unused, kind) != null;
}

/// Whether it is where a worker names an action.
fn names_action(fact: *const facts.Fact) bool {
    return switch (fact.kind) {
        .directive => facts.directive_of(fact).what == .failed,
        .call => facts.call_of(fact).what == .action,
        else => false,
    };
}

/// The room that facts take in a part.
fn bytes_of(rows: []const facts.Row) usize {
    var bytes: usize = 0;
    for (rows) |*row| bytes += 108 + row.action.len + row.name.len + row.text.len;
    return bytes;
}

fn action_make(
    arena: std.mem.Allocator,
    project: *const files.Project,
    used: *const Used,
    numbered: facts.Numbered,
    before: ?u16,
) error{OutOfMemory}!union(enum) {
    made: Action,
    input_damaged,
    not_emittable,
    action_too_large,
} {
    const none: std.ArrayListUnmanaged(Part) = .empty;
    const parts = used.by_action.get(numbered.name) orelse none;
    const sources = try arena.alloc(files.Source, parts.items.len);
    var named = std.ArrayList(?u16).init(arena);
    var bytes: usize = 100 + 2 * numbered.name.len;
    for (parts.items, sources) |*part, *source| {
        const file = &used.given.files[part.file];
        const plan = plan_of(used.given, file.path);
        source.* = .{
            .path = file.path,
            .language = file.language,
            .bytes = file.bytes,
            .text_hash = file.text_hash,
            .version = used.given.versions[part.file],
            .rows = part.own.items,
            .plan = if (plan) |one| .{ .version = one.version, .rows = part.plan.items } else null,
        };
        bytes += 250 + file.path.len + bytes_of(part.own.items) + bytes_of(part.plan.items);
        for (part.own.items) |*row| {
            const fact = used.fact_at(part, row);
            if (names_action(fact)) try named.append(used.number_of(fact.name));
        }
    }
    if (bytes > limits.part_bytes_max) return .action_too_large;
    const made = switch (try files.action_make(arena, project, &.{
        .name = numbered.name,
        .number = numbered.value,
        .number_before = before,
        .first = if (used.first) |name| std.mem.eql(u8, name, numbered.name) else false,
        .submitted = used.is_submitted(numbered.name),
        .named = named.items,
        .sources = sources,
    })) {
        .made => |made| made,
        .input_damaged => return .input_damaged,
        .not_emittable => return .not_emittable,
    };
    var writes = lines.Writes.init(arena);
    if (!try writes.add(numbered.value, made.made_of, &made.lines)) return .action_too_large;
    return .{ .made = .{
        .number = numbered.value,
        .made_of = made.made_of,
        .lines = made.lines,
    } };
}
