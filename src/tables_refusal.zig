//! Why no command runs on the tables this program is linked with
//! (`dte/tables.zig`): they are of another framework source, they break a
//! rule (`dte/tables_check.zig`), or they are not of the project whose Zig
//! handlers are compiled in (`native.zig`). Asked before anything else reads a table,
//! by every command of a project's server (`main.zig`) and of its program
//! for `check` (`check_main.zig`).
//!
//! A build makes both objects together and refuses a mistake at its line, so a
//! person meets none of these today. Nothing else makes the checks.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;
const native = @import("native.zig");
const protocol = @import("dte/protocol.zig");
const start_error = @import("dte/start_error.zig");
const tables_check = @import("dte/tables_check.zig");
const tables_file = @import("dte/tables.zig");

const Tables = tables_file.Tables;

/// What stands between this program and its tables.
pub const Refusal = union(enum) {
    /// Of another framework source: nothing else can be said of them.
    source,
    /// The sentence of the rule they break, in the memory of `said`.
    rule: []const u8,
    /// The Zig handlers compiled in are not the ones they name.
    handlers: native.Difference,
};

/// Null: the tables can be read.
pub fn refused(tables: *const Tables, said: *tables_check.Said) ?Refusal {
    tables_file.verify_source(tables) catch |err| switch (err) {
        error.TablesOfAnotherSource => return .source,
    };
    // Every refusal is said, each in its own words.
    tables_check.check(tables, said) catch {
        assert(said.sentence().len > 0);
        return .{ .rule = said.sentence() };
    };
    if (native.differs(tables)) |difference| return .{ .handlers = difference };
    return null;
}

pub fn write(writer: anytype, refusal: Refusal) !void {
    switch (refusal) {
        .source => try start_error.write(writer, .tables_other, "the project's tables were " ++
            "compiled from another framework source\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the tables are what the build made of the project's actions, and are " ++
            "linked to this program: what another source wrote in them cannot be read here\n" ++
            "  = help: build the project again, `kissly build`\n", .{}),
        .rule => |sentence| try start_error.write(writer, .tables_refused, "the project's " ++
            "tables are refused: {s}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the tables are what the build made of the project's actions, and no " ++
            "command runs on tables that break a rule\n" ++
            "  = help: build the project again, `kissly build`. If that changes nothing, it is " ++
            "a fault of Kissly, not of your project: report it, with these lines\n", .{sentence}),
        .handlers => |difference| try handlers_write(writer, difference),
    }
}

/// Only a server with Zig handlers of its own can be refused so, or one that
/// was to have them: no project of a user has any.
fn handlers_write(writer: anytype, difference: native.Difference) !void {
    try start_error.write(writer, .handlers_other, "{s} {s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a Zig handler is compiled into the server and called by its action's " ++
        "number, which is in the project's tables. The two are not of one project\n" ++
        "  = help: build the server again with the project it is for, so that its handlers " ++
        "and its tables are made together\n", switch (difference) {
        .absent => |name| .{ "this server was compiled without the project's Zig handlers: " ++
            "it has none for the action", name },
        .unsaid => |name| .{ "this server was compiled with Zig handlers the project does " ++
            "not have: it has one for the action", name },
        .status => |name| .{ "this server was compiled with Zig handlers of another " ++
            "project: the tables have another number for the status", name },
        .body => |name| .{ "this server was compiled with Zig handlers of another project: " ++
            "the tables have another body_max than it was compiled with, for the action", name },
    });
}

/// Whether the linked tables are refused. Why is then said, and the command is
/// to end.
pub fn linked_refused() bool {
    var said: tables_check.Said = .{};
    const refusal = refused(tables_file.get(), &said) orelse return false;
    write(std.io.getStdErr().writer(), refusal) catch {};
    return true;
}

const testing = std.testing;

test "tables refusal: the linked tables are refused for nothing" {
    try tables_file.verify();
    var said: tables_check.Said = .{};
    try testing.expectEqual(null, refused(tables_file.get(), &said));
    try testing.expect(!linked_refused());
}

test "tables refusal: the tables of another source, and nothing else is read of them" {
    var tables = tables_file.get().*;
    const last = tables.source_id.len - 1;
    tables.source_id[last] = if (tables.source_id[last] == '1') '2' else '1';
    // A rule is broken too, and not asked for.
    tables.operations = &.{};
    try testing.expectError(error.TablesOfAnotherSource, tables_file.verify_source(&tables));

    var said: tables_check.Said = .{};
    const refusal = refused(&tables, &said).?;
    try testing.expectEqual(.source, std.meta.activeTag(refusal));
    try testing.expectEqualStrings("", said.sentence());
    try expect_written(refusal, "error[tables_other]: the project's tables were compiled from " ++
        "another framework source\n");
}

test "tables refusal: a rule that is broken, in the check's words" {
    var tables = tables_file.get().*;
    tables.operations = &.{};
    try tables_file.verify_source(&tables);

    var said: tables_check.Said = .{};
    const refusal = refused(&tables, &said).?;
    try testing.expectEqualStrings(said.sentence(), refusal.rule);
    var first_line: [tables_check.sentence_size_max + 64]u8 = undefined;
    try expect_written(refusal, try std.fmt.bufPrint(
        &first_line,
        "error[tables_refused]: the project's tables are refused: {s}\n",
        .{said.sentence()},
    ));
}

test "tables refusal: the handlers compiled in are not the tables', either way round" {
    if (native.handlers.len == 0) return error.SkipZigTest;
    const handler = native.handlers[0];
    const linked = tables_file.get();

    // The tables have no Zig handler for it.
    var operations: [protocol.operations_max + 1]tables_file.OperationSaid = undefined;
    const copied = operations[0..linked.operations.len];
    stdx.copy_disjoint(.exact, tables_file.OperationSaid, copied, linked.operations);
    copied[handler.value].native = false;
    var tables = linked.*;
    tables.operations = copied;
    try expect_handlers_refused(&tables, "this server was compiled with Zig handlers the " ++
        "project does not have: it has one for the action ", handler.name);

    // And the other way round: they have one for an operation it has none for.
    const other = for (copied, 0..) |*said, value| {
        if (value == 0 or !said.exists or said.native or said.worker) continue;
        if (value == handler.value) continue;
        break said;
    } else return error.SkipZigTest;
    copied[handler.value].native = true;
    other.native = true;
    try expect_handlers_refused(&tables, "this server was compiled without the project's " ++
        "Zig handlers: it has none for the action ", other.name);
}

/// Asked of `differs` and not of `refused`: tables whose `native` alone was
/// turned break a rule of their own first, and its words would be said.
fn expect_handlers_refused(tables: *const Tables, said_first: []const u8, name: []const u8) !void {
    const refusal: Refusal = .{ .handlers = native.differs(tables).? };
    var first_line: [256]u8 = undefined;
    try expect_written(refusal, try std.fmt.bufPrint(
        &first_line,
        "error[handlers_other]: {s}{s}\n",
        .{ said_first, name },
    ));
}

/// What `refusal` is written as begins with `first_line`, and says what to do.
fn expect_written(refusal: Refusal, first_line: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buffer);
    try write(stream.writer(), refusal);
    const written = stream.getWritten();
    try testing.expectStringStartsWith(written, first_line);
    try testing.expect(std.mem.indexOf(u8, written, "\n  = help: ") != null);
}
