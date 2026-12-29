//! Arguments that commands took before and take no more, each refused
//! with what is typed now. Read before the flags are, by the CLI
//! (`cli.zig`) and by a project's server (`main.zig`), whichever is run:
//! `stdx.flags` would call each unexpected, and say no more. None of them
//! does anything.

const std = @import("std");
const command_error = @import("command_error.zig");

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
        .command = "reset",
        .argument = "--data=",
        .help = "leave it out: reset deletes the project's development data, in the folder " ++
            "`data` in .tigerweb names, and no other",
    },
    .{
        .command = "build",
        .argument = "--check",
        .help = "write `tiger-web build --locked`: it refuses when operations.json would change",
    },
    .{
        .command = "failures",
        .argument = "--raw",
        .help = "write `--export-text=<file>`: the call and its answer, as text. " ++
            "`--export=<file>` copies the record itself",
    },
};

/// Commands that are gone, whatever comes after them.
const gone_commands = [_]struct { command: []const u8, help: []const u8 }{
    .{
        .command = "schema",
        .help = "write `tiger-web reset`, in the project: it deletes the project's development " ++
            "data, and takes no folder. A start makes the tables, from schema.sql and " ++
            "migrations/",
    },
    .{
        .command = "benchmark",
        .help = "leave it out: it sent the requests of the framework's own shop, which no " ++
            "other project has",
    },
};

const failures_count_help = "how many failures are kept is a line of .tigerweb: " ++
    "`failures_max = <n>`, where 0 keeps none. `--failures` says what is kept of each: " ++
    "failures, inputs or calls";

const data_help = "leave it out: the project's own data is what is read. Another folder is " ++
    "named with `--data=<folder>`";

const folder_help = "leave the folder out: the project's actions are in src/, and the command " ++
    "is the same from any folder of the project";

/// What is typed now: said, or a line with what was typed in it.
const Help = union(enum) {
    text: []const u8,
    create: []const u8,
    trace: struct { port: ?[]const u8 = null, size: ?[]const u8 = null },

    pub fn format(help: Help, comptime _: []const u8, _: anytype, writer: anytype) !void {
        switch (help) {
            .text => |text| try writer.writeAll(text),
            .create => |folder| try writer.print("write `tiger-web create --data={s}`", .{folder}),
            .trace => |given| {
                try writer.print("write `tiger-web trace --port={s} --seconds=30", .{
                    given.port orelse "<n>",
                });
                if (given.size) |size| try writer.print(" --file-max={s}", .{size});
                try writer.writeAll("`: it ends by itself, or at Ctrl-C");
            },
        }
    }
};

pub const Refusal = struct {
    command: []const u8,
    /// Null: the command itself is gone.
    argument: ?[]const u8,
    help: Help,

    pub fn write(refusal: *const Refusal, writer: anytype) !void {
        const argument = refusal.argument orelse {
            return command_error.write(writer, .command_gone, "there is no command `{s}` any " ++
                "more\n" ++
                "  = help: {}\n", .{ refusal.command, refusal.help });
        };
        try command_error.write(writer, .argument_gone, "`{s}` does not take `{s}` any more\n" ++
            "  = help: {}\n", .{ refusal.command, argument, refusal.help });
    }
};

/// The first argument of a command line that is gone. `arguments` begins
/// after the program's name, with the command.
pub fn find(arguments: []const [*:0]const u8) ?Refusal {
    if (arguments.len == 0) return null;
    const command = std.mem.span(arguments[0]);
    for (gone_commands) |entry| {
        if (!std.mem.eql(u8, entry.command, command)) continue;
        return .{ .command = command, .argument = null, .help = .{ .text = entry.help } };
    }
    if (std.mem.eql(u8, command, "trace")) return trace_find(arguments[1..]);
    var value_next = false;
    for (arguments[1..]) |argument_z| {
        const argument = std.mem.span(argument_z);
        // `--port 3000`: the value of a flag, which is its own mistake
        // (`stdx.flags`), and no folder.
        const value = value_next;
        value_next = std.mem.startsWith(u8, argument, "--") and
            std.mem.indexOfScalar(u8, argument, '=') == null;
        if (value and !std.mem.startsWith(u8, argument, "-")) continue;
        if (help_of(command, argument)) |help| {
            return .{ .command = command, .argument = argument, .help = .{ .text = help } };
        }
        if (std.mem.eql(u8, command, "create") and argument.len > 0 and argument[0] != '-') {
            return .{ .command = command, .argument = argument, .help = .{ .create = argument } };
        }
    }
    return null;
}

/// `trace --max=<size> :<port>`, in any order: the new line has both.
fn trace_find(arguments: []const [*:0]const u8) ?Refusal {
    const size_flag = "--max=";
    var first: ?[]const u8 = null;
    var help: Help = .{ .trace = .{} };
    for (arguments) |argument_z| {
        const argument = std.mem.span(argument_z);
        if (std.mem.startsWith(u8, argument, size_flag)) {
            help.trace.size = argument[size_flag.len..];
        } else if (std.mem.startsWith(u8, argument, ":")) {
            help.trace.port = argument[1..];
        } else continue;
        if (first == null) first = argument;
    }
    const argument = first orelse return null;
    return .{ .command = "trace", .argument = argument, .help = help };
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
        .{ "reset", "--data=/srv/shop", "in .tigerweb names, and no other" },
        .{ "build", "--check", "`tiger-web build --locked`" },
        .{ "failures", "--raw", "`--export-text=<file>`" },
    };
    try std.testing.expectEqual(gone.len, typed.len);
    for (typed) |argument| {
        const refusal = find(&.{ argument[0], argument[1] }).?;
        try std.testing.expect(std.mem.indexOf(u8, refusal.help.text, argument[2]) != null);
    }
    for ([_][]const [*:0]const u8{
        &.{"schema"}, &.{ "schema", "reset" }, &.{ "schema", "--data=/srv/shop", "reset" },
    }) |line| {
        const refusal = find(line).?;
        try std.testing.expectEqual(null, refusal.argument);
        const help = refusal.help.text;
        try std.testing.expect(std.mem.startsWith(u8, help, "write `tiger-web reset`"));
    }
    try std.testing.expectEqual(null, find(&.{ "benchmark", "--ops=x:1" }).?.argument);
    try std.testing.expectEqual(null, find(&.{"reset"}));
    for ([_][*:0]const u8{ "build", "dev", "check" }) |command| {
        try std.testing.expectEqualStrings(folder_help, find(&.{ command, "src/" }).?.help.text);
        try std.testing.expectEqual(null, find(&.{command}));
    }
    for ([_][*:0]const u8{ "--failures=0", "--failures=256" }) |argument| {
        const refusal = find(&.{ "start", argument }).?;
        try std.testing.expectEqualStrings(failures_count_help, refusal.help.text);
    }
    try std.testing.expectEqual(null, find(&.{ "start", "--failures=calls", "--log=warn" }));
    for ([_][*:0]const u8{ "failures", "replay" }) |command| {
        try std.testing.expectEqualStrings(data_help, find(&.{ command, "." }).?.help.text);
        try std.testing.expectEqual(null, find(&.{ command, "3f9a0c51" }));
    }
    try std.testing.expectEqual(null, find(&.{ "check", "tests/home.test" }));
    try std.testing.expectEqual(null, find(&.{ "build", "--locked" }));
    try std.testing.expectEqual(null, find(&.{ "dev", "--port", "21731" }));
    try std.testing.expectEqual(null, find(&.{ "new", "--ts", "app" }));
    try std.testing.expectEqual(null, find(&.{ "start", "--port=3000", "--data=/srv/shop" }));
    try std.testing.expectEqual(null, find(&.{}));
}

test "arguments gone: the new line has what was typed in it" {
    const cases = [_]struct { []const [*:0]const u8, []const u8 }{
        .{ &.{ "create", "/var/lib/shop" }, "error[argument_gone]: `create` does not take " ++
            "`/var/lib/shop` " ++
            "any more\n  = help: write `tiger-web create --data=/var/lib/shop`\n" },
        .{ &.{ "trace", "--max=50mb", ":3000" }, "error[argument_gone]: `trace` does not take " ++
            "`--max=50mb` " ++
            "any more\n  = help: write `tiger-web trace --port=3000 --seconds=30 " ++
            "--file-max=50mb`: it ends by itself, or at Ctrl-C\n" },
        .{ &.{ "trace", ":3000" }, "error[argument_gone]: `trace` does not take `:3000` any " ++
            "more\n" ++
            "  = help: write `tiger-web trace --port=3000 --seconds=30`: it ends by itself, " ++
            "or at Ctrl-C\n" },
        .{ &.{ "trace", "--max=1gb" }, "error[argument_gone]: `trace` does not take " ++
            "`--max=1gb` any more\n" ++
            "  = help: write `tiger-web trace --port=<n> --seconds=30 --file-max=1gb`: it ends " ++
            "by itself, or at Ctrl-C\n" },
    };
    for (cases) |case| {
        var buffer: [512]u8 = undefined;
        var said = std.io.fixedBufferStream(&buffer);
        try find(case[0]).?.write(said.writer());
        try std.testing.expectEqualStrings(case[1], said.getWritten());
    }
    try std.testing.expectEqual(null, find(&.{ "create", "--data=/var/lib/shop" }));
    try std.testing.expectEqual(null, find(&.{ "create", "--data", "/var/lib/shop" }));
    try std.testing.expectEqual(null, find(&.{ "trace", "--port=3000", "--seconds=30" }));
    try std.testing.expectEqual(null, find(&.{ "trace", "trace-1.json" }));
}
