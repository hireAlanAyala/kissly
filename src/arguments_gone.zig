//! Arguments that commands took before and take no more, each refused
//! with what is typed now. Read before the flags are, by the CLI
//! (`cli.zig`) and by a project's server (`main.zig`), whichever is run:
//! `stdx.flags` would call each unexpected, and say no more. None of them
//! does anything.

const std = @import("std");

const Gone = struct {
    command: []const u8,
    /// The whole argument, or its beginning when it ends with `=`.
    argument: []const u8,
    /// What is typed now, and nothing else, after "= help: ".
    help: []const u8,
};

const gone = [_]Gone{
    .{
        .command = "start",
        .argument = "--",
        .help = "end the command before the `--`: the server starts the processes that run " ++
            "the project's handlers itself",
    },
    .{ .command = "start", .argument = "--log-quiet", .help = "write `--log=warn`" },
    .{ .command = "start", .argument = "--log-debug", .help = "write `--log=debug`" },
    .{
        .command = "start",
        .argument = "--log-trace",
        .help = "write `--log=trace`, which also logs what `--log=debug` does",
    },
    .{ .command = "start", .argument = "--failures-inputs", .help = "write `--failures=inputs`" },
    .{ .command = "start", .argument = "--failures-calls", .help = "write `--failures=calls`" },
    .{
        .command = "start",
        .argument = "--failures-on-page",
        .help = "leave it out: a server started with `--development` shows a failure's record " ++
            "on its page, and no other does",
    },
    .{
        .command = "failures",
        .argument = "--raw",
        .help = "write `--export-text=<file>`: the call and its answer, as text. " ++
            "`--export=<file>` copies the record itself",
    },
};

const failures_count_help = "how many failures are kept is a line of .tigerweb: " ++
    "`failures_max = <n>`, where 0 keeps none. `--failures` says what is kept of each: " ++
    "failures, inputs or calls";

const data_help = "leave it out: the project's own data is what is read. Another folder is " ++
    "named with `--data=<folder>`";

const folder_help = "leave the folder out: the project's actions are in src/, and the command " ++
    "is the same from any folder of the project";

pub const Refusal = struct {
    command: []const u8,
    argument: []const u8,
    help: []const u8,

    pub fn write(refusal: *const Refusal, writer: anytype) !void {
        try writer.print("error: `{s}` does not take `{s}` any more\n  = help: {s}\n", .{
            refusal.command, refusal.argument, refusal.help,
        });
    }
};

/// The first argument of a command line that is gone. `arguments` begins
/// after the program's name, with the command.
pub fn find(arguments: []const [*:0]const u8) ?Refusal {
    if (arguments.len == 0) return null;
    const command = std.mem.span(arguments[0]);
    for (arguments[1..]) |argument_z| {
        const argument = std.mem.span(argument_z);
        if (help_of(command, argument)) |help| {
            return .{ .command = command, .argument = argument, .help = help };
        }
    }
    return null;
}

fn help_of(command: []const u8, argument: []const u8) ?[]const u8 {
    for (gone) |entry| {
        if (!std.mem.eql(u8, entry.command, command)) continue;
        if (std.mem.endsWith(u8, entry.argument, "=")) {
            if (std.mem.startsWith(u8, argument, entry.argument)) return entry.help;
        } else {
            if (std.mem.eql(u8, argument, entry.argument)) return entry.help;
        }
    }
    if (std.mem.eql(u8, command, "start")) {
        // Words are what it takes now, and digits what it took.
        const before = "--failures=";
        if (std.mem.startsWith(u8, argument, before) and argument.len > before.len and
            std.ascii.isDigit(argument[before.len])) return failures_count_help;
    }
    const reads = std.mem.eql(u8, command, "failures") or std.mem.eql(u8, command, "replay");
    if (reads and std.mem.eql(u8, argument, ".")) return data_help;
    const builds = std.mem.eql(u8, command, "build") or std.mem.eql(u8, command, "dev") or
        std.mem.eql(u8, command, "check");
    if (builds) {
        const plain = argument.len > 0 and argument[0] != '-';
        if (plain and !std.mem.endsWith(u8, argument, ".test")) return folder_help;
    }
    return null;
}

test "arguments gone: each is refused with what is typed now, and no other is" {
    // Written out, and not read from the table: a line lost from it is
    // an argument that says nothing of what to type.
    const typed = [_]struct { [*:0]const u8, [*:0]const u8, []const u8 }{
        .{ "start", "--", "end the command before" },
        .{ "start", "--log-quiet", "`--log=warn`" },
        .{ "start", "--log-debug", "`--log=debug`" },
        .{ "start", "--log-trace", "`--log=trace`" },
        .{ "start", "--failures-inputs", "`--failures=inputs`" },
        .{ "start", "--failures-calls", "`--failures=calls`" },
        .{ "start", "--failures-on-page", "`--development`" },
        .{ "failures", "--raw", "`--export-text=<file>`" },
    };
    try std.testing.expectEqual(gone.len, typed.len);
    for (typed) |argument| {
        const refusal = find(&.{ argument[0], argument[1] }).?;
        try std.testing.expect(std.mem.indexOf(u8, refusal.help, argument[2]) != null);
    }
    for ([_][*:0]const u8{ "build", "dev", "check" }) |command| {
        try std.testing.expectEqualStrings(folder_help, find(&.{ command, "src/" }).?.help);
        try std.testing.expectEqual(null, find(&.{command}));
    }
    for ([_][*:0]const u8{ "--failures=0", "--failures=256" }) |argument| {
        const refusal = find(&.{ "start", argument }).?;
        try std.testing.expectEqualStrings(failures_count_help, refusal.help);
    }
    try std.testing.expectEqual(null, find(&.{ "start", "--failures=calls", "--log=warn" }));
    for ([_][*:0]const u8{ "failures", "replay" }) |command| {
        try std.testing.expectEqualStrings(data_help, find(&.{ command, "." }).?.help);
        try std.testing.expectEqual(null, find(&.{ command, "3f9a0c51" }));
    }
    try std.testing.expectEqual(null, find(&.{ "check", "tests/home.test" }));
    try std.testing.expectEqual(null, find(&.{ "build", "--check" }));
    try std.testing.expectEqual(null, find(&.{ "new", "--ts", "app" }));
    try std.testing.expectEqual(null, find(&.{ "start", "--port=3000", "--data=/srv/shop" }));
    try std.testing.expectEqual(null, find(&.{}));
}
