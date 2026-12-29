//! A project's settings, its `.tigerweb` file: what may be in it, read
//! by the CLI (`cli.zig`) and by the project's server (`main.zig`), so
//! that a line one of them refuses the other does not take. The CLI
//! reads the version and the limits a build is made with; the server
//! reads, each time it is run, where the data is and how many failures
//! it keeps, so that a changed line needs no build.

const std = @import("std");
const assert = std.debug.assert;
const failure_record = @import("framework/failure_record.zig");
const project_root = @import("project_root.zig");

/// The keys of a .tigerweb file: the one list. The file is read into a
/// value per key (`Settings.values`), so a key the code reads is
/// named by this enum and cannot be missing from it, and a key the
/// file has that is not here stops the command that reads it: a
/// misspelt key would otherwise do nothing and tell nobody.
pub const Key = enum { version, data, body_max, failures_max, unit_tests };

/// "version, data, ...", for the message about an unknown key.
const keys_text = keys: {
    var text: []const u8 = "";
    for (std.meta.fieldNames(Key), 0..) |name, index| {
        text = text ++ (if (index == 0) "" else ", ") ++ name;
    }
    break :keys text;
};

/// A .tigerweb file, read and checked. The values are slices of
/// `content`, which the caller frees.
pub const Settings = struct {
    content: []const u8,
    values: std.EnumArray(Key, ?[]const u8),

    /// The folder the project's data is in: `dev`'s, and what every
    /// command that is not told another by `--data` reads.
    pub fn data(settings: *const Settings) []const u8 {
        return settings.values.get(.data) orelse ".";
    }

    /// The command `check` runs beside the written tests, for the
    /// project's tests of plain functions (`check_units.zig`). Null: the
    /// file names none.
    pub fn unit_tests(settings: *const Settings) ?[]const u8 {
        return settings.values.get(.unit_tests);
    }

    /// Whether `failures_max` is a number the failure record takes, said
    /// on `writer` when it is not. Null: the file does not say.
    pub fn failures_max(settings: *const Settings, writer: anytype) error{Refused}!?u32 {
        const text = settings.values.get(.failures_max) orelse return null;
        const range = std.fmt.comptimePrint("it is how many failures the server keeps, from 0 " ++
            "(none) to {d}; without the line, {d}", .{
            failure_record.slots_max, failure_record.slots_default,
        });
        const value = std.fmt.parseInt(u32, text, 10) catch {
            writer.print("error: .tigerweb: failures_max = {s} is not a number; {s}\n", .{
                text, range,
            }) catch {};
            return error.Refused;
        };
        if (value <= failure_record.slots_max) return value;
        writer.print("error: .tigerweb: failures_max = {d} is out of range; {s}\n", .{
            value, range,
        }) catch {};
        return error.Refused;
    }
};

/// Read the file in the working directory, which is the project's folder
/// (`project_root.enter`). Null when it is not there.
pub fn read(allocator: std.mem.Allocator, writer: anytype) error{Refused}!?Settings {
    const cwd = std.fs.cwd();
    const content = cwd.readFileAlloc(allocator, project_root.settings_name, 4096) catch |err| {
        switch (err) {
            error.FileNotFound => return null,
            else => {},
        }
        writer.print("error: .tigerweb could not be read: {s}\n", .{@errorName(err)}) catch {};
        return error.Refused;
    };
    const values = parse(writer, content) orelse {
        allocator.free(content);
        return error.Refused;
    };
    return .{ .content = content, .values = values };
}

/// The lines of a .tigerweb file. A line is blank, a comment (`#` in
/// its first column), or `key = value`: the key in the first column,
/// one of `Key`, at most once in the file, and a value that
/// is not empty. Spaces around `=` and at the end of the line are not
/// part of the key or the value; a `\r` before the newline is dropped.
/// Anything else prints the file, the line and what is wrong with it,
/// and returns null.
fn parse(writer: anytype, content: []const u8) ?std.EnumArray(Key, ?[]const u8) {
    var values = std.EnumArray(Key, ?[]const u8).initFill(null);
    var lines_given = std.EnumArray(Key, u32).initFill(0);
    var line_number: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line_raw| {
        line_number += 1;
        const line = std.mem.trimRight(u8, line_raw, " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '#') continue;

        const equals = std.mem.indexOfScalar(u8, line, '=') orelse {
            line_refuse(writer, line_number, "the line is not `key = value`: `{s}`", .{line});
            return null;
        };
        const key_text = std.mem.trimRight(u8, line[0..equals], " \t");
        const value = std.mem.trimLeft(u8, line[equals + 1 ..], " \t");
        if (key_text.len == 0 or line[0] == ' ' or line[0] == '\t') {
            line_refuse(
                writer,
                line_number,
                "the line is not `key = value` with the key in the first column: `{s}`",
                .{line},
            );
            return null;
        }
        const key = std.meta.stringToEnum(Key, key_text) orelse {
            if (key_gone(writer, line_number, key_text)) return null;
            if (key_near(key_text)) |near| {
                line_refuse(
                    writer,
                    line_number,
                    "unknown key `{s}`; did you mean `{s}`? The keys are: " ++
                        keys_text,
                    .{ key_text, @tagName(near) },
                );
            } else {
                line_refuse(
                    writer,
                    line_number,
                    "unknown key `{s}`. The keys are: " ++ keys_text,
                    .{key_text},
                );
            }
            return null;
        };
        if (values.get(key) != null) {
            line_refuse(writer, line_number, "`{s}` is given twice, first on line {d}", .{
                key_text,
                lines_given.get(key),
            });
            return null;
        }
        if (value.len == 0) {
            line_refuse(writer, line_number, "`{s}` has no value", .{key_text});
            return null;
        }
        values.set(key, value);
        lines_given.set(key, line_number);
    }
    return values;
}

/// A line that projects had until 2026-12-27, said with what is in its
/// place. False for any other key.
fn key_gone(writer: anytype, line_number: u32, key_text: []const u8) bool {
    if (std.mem.eql(u8, key_text, "build")) {
        line_refuse(writer, line_number, "the `build` line is gone\n" ++
            "  = why: `tiger-web` runs its own code generation, and no command of the " ++
            "project's\n" ++
            "  = help: take the line out. A command of your own is run before " ++
            "`tiger-web build`", .{});
        return true;
    }
    if (std.mem.eql(u8, key_text, "start")) {
        line_refuse(writer, line_number, "the `start` line is gone\n" ++
            "  = why: the server starts the processes that run the handlers itself\n" ++
            "  = help: take the line out", .{});
        return true;
    }
    return false;
}

fn line_refuse(
    writer: anytype,
    line_number: u32,
    comptime format: []const u8,
    args: anytype,
) void {
    assert(line_number > 0);
    writer.print("error: .tigerweb:{d}: " ++ format ++ "\n", .{line_number} ++ args) catch {};
}

/// The one key `key_text` is a misspelling of: the key at the least
/// edit distance (insert, delete or replace a character), if that is at
/// most 2 and no other key is as near. Null otherwise.
fn key_near(key_text: []const u8) ?Key {
    // Longer than any key by more than the distance asked for: not near.
    const key_length_max = 12 + 2;
    comptime for (std.meta.fieldNames(Key)) |name| {
        assert(name.len + 2 <= key_length_max);
    };
    if (key_text.len > key_length_max) return null;

    var near: ?Key = null;
    var near_distance: usize = 2 + 1;
    var near_tied = false;
    for (std.enums.values(Key)) |key| {
        const distance = edit_distance(key_length_max, key_text, @tagName(key));
        if (distance < near_distance) {
            near = key;
            near_distance = distance;
            near_tied = false;
        } else if (distance == near_distance) {
            near_tied = true;
        }
    }
    if (near_tied) return null;
    return near;
}

/// Levenshtein distance of two strings of at most `length_max` bytes,
/// one row at a time.
fn edit_distance(comptime length_max: usize, a: []const u8, b: []const u8) usize {
    assert(a.len <= length_max);
    assert(b.len <= length_max);
    var row: [length_max + 1]usize = undefined;
    for (row[0 .. b.len + 1], 0..) |*cell, index| cell.* = index;
    for (a, 0..) |a_byte, a_index| {
        var diagonal = row[0];
        row[0] = a_index + 1;
        for (b, 0..) |b_byte, b_index| {
            const above = row[b_index + 1];
            const replace = diagonal + @intFromBool(a_byte != b_byte);
            row[b_index + 1] = @min(replace, @min(above, row[b_index]) + 1);
            diagonal = above;
        }
    }
    return row[b.len];
}

test "settings: every key is read, and what is not one is refused" {
    const words = std.io.null_writer;
    const text = "# A comment\n\nversion = 1.2.3\r\ndata=var/data\nbody_max  =  9\n" ++
        "failures_max = 32\nunit_tests = node --test \"a=*.ts\"\n";
    const settings: Settings = .{ .content = text, .values = parse(words, text).? };
    try std.testing.expectEqualStrings("1.2.3", settings.values.get(.version).?);
    try std.testing.expectEqualStrings("var/data", settings.data());
    try std.testing.expectEqualStrings("9", settings.values.get(.body_max).?);
    try std.testing.expectEqual(32, try settings.failures_max(words));
    try std.testing.expectEqualStrings("node --test \"a=*.ts\"", settings.unit_tests().?);

    const empty: Settings = .{ .content = "", .values = parse(words, "").? };
    try std.testing.expectEqualStrings(".", empty.data());
    try std.testing.expectEqual(null, try empty.failures_max(words));
    try std.testing.expectEqual(null, empty.unit_tests());

    for ([_][]const u8{ "start = node\n", "data\n", " data = .\n", "data =\n", "x = 1\n" }) |line| {
        try std.testing.expectEqual(null, parse(words, line));
    }
    try std.testing.expectEqual(null, parse(words, "data = a\ndata = b\n"));
}

test "settings: failures_max is from none to the record's most" {
    const words = std.io.null_writer;
    for ([_]struct { []const u8, error{Refused}!?u32 }{
        .{ "failures_max = 0", 0 },
        .{ "failures_max = 16384", 16_384 },
        .{ "failures_max = 16385", error.Refused },
        .{ "failures_max = many", error.Refused },
        .{ "failures_max = -1", error.Refused },
    }) |case| {
        const settings: Settings = .{ .content = case[0], .values = parse(words, case[0]).? };
        try std.testing.expectEqual(case[1], settings.failures_max(words));
    }
}
