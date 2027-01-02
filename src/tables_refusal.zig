//! Why no command runs on the tables this program is linked with
//! (`dte/tables.zig`): they are of another framework source, or they break a
//! rule (`dte/tables_check.zig`). Asked before anything else reads a table,
//! by every command of a project's server (`main.zig`) and of its program
//! for `check` (`check_main.zig`).
//!
//! A build makes both objects together, and the compiler still makes the
//! same checks, so a person meets neither today.

const std = @import("std");
const assert = std.debug.assert;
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
    }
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

/// What `refusal` is written as begins with `first_line`, and says what to do.
fn expect_written(refusal: Refusal, first_line: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buffer);
    try write(stream.writer(), refusal);
    const written = stream.getWritten();
    try testing.expectStringStartsWith(written, first_line);
    try testing.expect(std.mem.indexOf(u8, written, "\n  = help: ") != null);
}
