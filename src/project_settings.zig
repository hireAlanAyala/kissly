//! A project's settings, its `.framework` file: what may be in it, read
//! by the CLI (`cli.zig`) and by the project's server (`main.zig`), so
//! that a line one of them refuses the other does not take. The CLI
//! reads the version and the limits a build is made with; the server
//! reads, each time it is run, where the data is and how many failures
//! it keeps, so that a changed line needs no build.

const std = @import("std");
const start_error = @import("framework/start_error.zig");
const assert = std.debug.assert;
const stdx = @import("stdx");
const failure_record = @import("framework/failure_record.zig");
const project_root = @import("project_root.zig");

/// The keys of a .framework file: the one list. The file is read into a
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

/// A .framework file, read and checked. The values are slices of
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
        const value = std.fmt.parseInt(u32, text, 10) catch {
            start_error.write(writer, .setting_invalid, "`failures_max = {s}` is not a number\n" ++
                "  --> .framework\n" ++
                "  = why: it is how many failures the server keeps, from 0 (none) to {d}\n" ++
                "  = help: correct the line, or leave it out: without it, {d}\n", .{
                text, failure_record.slots_max, failure_record.slots_default,
            }) catch {};
            return error.Refused;
        };
        if (value <= failure_record.slots_max) return value;
        start_error.write(writer, .setting_invalid, "`failures_max = {d}` is out of range\n" ++
            "  --> .framework\n" ++
            "  = why: it is how many failures the server keeps, from 0 (none) to {d}\n" ++
            "  = help: correct the line, or leave it out: without it, {d}\n", .{
            value, failure_record.slots_max, failure_record.slots_default,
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
        start_error.write(writer, .settings_unread, ".framework could not be read\n" ++
            "  = cause: {s}\n" ++
            "  = help: `ls -l .framework` says whose it is and how large: it is at most 4096 " ++
            "bytes\n", .{@errorName(err)}) catch {};
        return error.Refused;
    };
    const values = parse(writer, content) orelse {
        allocator.free(content);
        return error.Refused;
    };
    return .{ .content = content, .values = values };
}

/// The lines of a .framework file. A line is blank, a comment (`#` in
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
            line_form_write(writer, line_number, line);
            return null;
        };
        const key_text = std.mem.trimRight(u8, line[0..equals], " \t");
        const value = std.mem.trimLeft(u8, line[equals + 1 ..], " \t");
        if (key_text.len == 0 or line[0] == ' ' or line[0] == '\t') {
            line_form_write(writer, line_number, line);
            return null;
        }
        const key = std.meta.stringToEnum(Key, key_text) orelse {
            if (key_gone(writer, line_number, key_text)) return null;
            if (key_near(key_text)) |near| {
                start_error.write(writer, .setting_unknown, "there is no setting `{s}`\n" ++
                    "  --> .framework:{d}\n" ++
                    "  = help: write `{s}`\n", .{ key_text, line_number, @tagName(near) }) catch {};
            } else {
                start_error.write(writer, .setting_unknown, "there is no setting `{s}`\n" ++
                    "  --> .framework:{d}\n" ++
                    "  = help: the settings are " ++ keys_text ++ "\n", .{
                    key_text, line_number,
                }) catch {};
            }
            return null;
        };
        if (values.get(key) != null) {
            start_error.write(writer, .setting_twice, "`{s}` is given twice\n" ++
                "  --> .framework:{d}\n" ++
                "  --> .framework:{d}\n" ++
                "  = help: leave one of the two lines\n", .{
                key_text, lines_given.get(key), line_number,
            }) catch {};
            return null;
        }
        if (value.len == 0) {
            start_error.write(writer, .setting_empty, "`{s}` has no value\n" ++
                "  --> .framework:{d}\n" ++
                "  = help: write one after the `=`, or take the line out\n", .{
                key_text, line_number,
            }) catch {};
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
        start_error.write(writer, .setting_gone, "the `build` line is gone\n" ++
            "  --> .framework:{d}\n" ++
            "  = why: `kissly` runs its own code generation, and no command of the " ++
            "project's\n" ++
            "  = help: take the line out. A command of your own is run before " ++
            "`kissly build`\n", .{line_number}) catch {};
        return true;
    }
    if (std.mem.eql(u8, key_text, "start")) {
        start_error.write(writer, .setting_gone, "the `start` line is gone\n" ++
            "  --> .framework:{d}\n" ++
            "  = why: the server starts the processes that run the handlers itself\n" ++
            "  = help: take the line out\n", .{line_number}) catch {};
        return true;
    }
    return false;
}

fn line_form_write(writer: anytype, line_number: u32, line: []const u8) void {
    assert(line_number > 0);
    start_error.write(writer, .setting_form, "a line is not `key = value`: `{s}`\n" ++
        "  --> .framework:{d}\n" ++
        "  = help: begin it with the key, in the first column, or with `#` for a comment\n", .{
        line, line_number,
    }) catch {};
}

/// The one key `key_text` is a misspelling of (`stdx.near`).
fn key_near(key_text: []const u8) ?Key {
    const name = stdx.near(std.meta.fieldNames(Key), key_text) orelse return null;
    return std.meta.stringToEnum(Key, name).?;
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
