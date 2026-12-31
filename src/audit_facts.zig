//! What the build knows of a project for the list an auditor reads
//! (`check_audit_list.zig`): its rules and who writes each column, read
//! from the code (`annotation_audit.zig`). The CLI writes them to a file
//! for the program that plays the tests (`check_main.zig`), which adds
//! what the tests reached. Between two programs of one `kissly check`,
//! never kept: so JSON of the struct itself, and no version.

const std = @import("std");
const assert = std.debug.assert;

/// The most bytes of the file. What it bounds: what `check` reads into
/// memory of a file the CLI wrote a moment before. Why this number: the
/// handler files it is made of are at most a few MiB together in any
/// application met, and each fact is a line of one. A larger one stops
/// `check` with an error; `read` checks.
const file_size_max = 64 * 1024 * 1024;

/// A status an action can answer.
pub const Status = struct {
    action: []const u8,
    status: []const u8,
    file: []const u8,
    /// Every return of it says `keep: true`: what the action wrote before
    /// it stays. Without it a status that is not `ok` saves nothing.
    keeps: bool = false,
};

pub const Worker = struct { name: []const u8, file: []const u8 };

/// An `assert` of the project's code, by what it says: its line moves.
pub const Assert = struct {
    file: []const u8,
    /// Its condition, on one line.
    condition: []const u8,
    /// Which of those with this condition in this file it is, from 1.
    number: u32,
    /// Where it is now, from 1, as a stack's frame says it.
    line: u32,
    column: u32,
    /// It is in a worker's own function, which `check` does not run.
    in_worker: bool,
};

/// What the schema holds of a table, as SQL.
pub const Constraint = struct { table: []const u8, text: []const u8 };

pub const Column = struct {
    table: []const u8,
    name: []const u8,
    /// The values its `CHECK` lists, as text; null when none lists them.
    values: ?[]const []const u8,
};

/// An action that writes a column: in a row it makes, or changing one.
pub const Write = struct {
    /// Its place in `Facts.columns`.
    column: u32,
    action: []const u8,
    file: []const u8,
    makes: bool,
    changes: bool,
};

/// An action that deletes rows of a table.
pub const Delete = struct { table: []const u8, action: []const u8, file: []const u8 };

/// An action or a worker whose SQL reads a column.
pub const Read = struct {
    table: []const u8,
    /// Null: rows of the table are found or counted, and no column of them
    /// is read (`SELECT count(*)`).
    column: ?[]const u8,
    /// The action, or the worker.
    action: []const u8,
    file: []const u8,
    /// What reads it, where the SQL itself does not: `view cheap`,
    /// `trigger counted`, `a foreign key`. Empty when the SQL does.
    through: []const []const u8,
};

/// How a query finds its rows: one fact of its plan
/// (`annotation_plans.zig`), so a query has a line of these for each.
pub const Query = struct {
    action: []const u8,
    /// What the code calls the query's answer, or what it does: `orders`,
    /// `UPDATE orders`.
    name: []const u8,
    file: []const u8,
    /// `finds by orders.user_id`.
    how: []const u8,
};

/// An action whose handle deletes packed files (`pack.delete`).
pub const PackDelete = struct { action: []const u8, file: []const u8 };

/// What the build could not read, said so that the list is not taken for
/// whole.
pub const Unread = struct { place: []const u8, why: []const u8 };

pub const Facts = struct {
    statuses: []const Status = &.{},
    workers: []const Worker = &.{},
    asserts: []const Assert = &.{},
    constraints: []const Constraint = &.{},
    columns: []const Column = &.{},
    writes: []const Write = &.{},
    deletes: []const Delete = &.{},
    reads: []const Read = &.{},
    queries: []const Query = &.{},
    pack_deletes: []const PackDelete = &.{},
    unread: []const Unread = &.{},
};

pub fn write(path: []const u8, facts: *const Facts) !void {
    for (facts.writes) |*found| {
        assert(found.column < facts.columns.len);
        assert(found.makes or found.changes);
    }
    const file = try std.fs.cwd().createFile(path, .{});
    defer file.close();

    var buffered = std.io.bufferedWriter(file.writer());
    try std.json.stringify(facts.*, .{}, buffered.writer());
    try buffered.flush();
}

pub fn read(arena: std.mem.Allocator, path: []const u8) !Facts {
    const text = try std.fs.cwd().readFileAlloc(arena, path, file_size_max);
    return parse(arena, text);
}

fn parse(arena: std.mem.Allocator, text: []const u8) !Facts {
    const facts = try std.json.parseFromSliceLeaky(Facts, arena, text, .{});
    for (facts.writes) |*found| {
        if (found.column >= facts.columns.len) return error.AuditFactsInvalid;
    }
    return facts;
}

test "audit_facts: what is written is read" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const facts: Facts = .{
        .statuses = &.{.{ .action = "buy", .status = "sold_out", .file = "src/buy.ts" }},
        .asserts = &.{.{
            .file = "src/buy.ts",
            .condition = "name !== \"a\\n\t`é`\"",
            .number = 2,
            .line = 3,
            .column = 5,
            .in_worker = false,
        }},
        .columns = &.{
            .{ .table = "orders", .name = "state", .values = &.{ "", "it's" } },
            .{ .table = "orders", .name = "total", .values = null },
        },
        .writes = &.{.{
            .column = 1,
            .action = "buy",
            .file = "src/buy.ts",
            .makes = true,
            .changes = false,
        }},
        .reads = &.{
            .{
                .table = "orders",
                .column = "state",
                .action = "buy",
                .file = "src/buy.ts",
                .through = &.{ "view open", "a foreign key" },
            },
            .{
                .table = "orders",
                .column = null,
                .action = "buy",
                .file = "src/buy.ts",
                .through = &.{},
            },
        },
    };
    const text = try std.json.stringifyAlloc(arena, facts, .{});
    try std.testing.expectEqualDeep(facts, try parse(arena, text));

    var wrong = facts;
    wrong.columns = &.{};
    const wrong_text = try std.json.stringifyAlloc(arena, wrong, .{});
    try std.testing.expectError(error.AuditFactsInvalid, parse(arena, wrong_text));
}
