//! What `kissly repl`'s two programs both say of the command: the CLI
//! (`cli.zig`), which refuses what it can before anything is built, and
//! the program that plays the run (`repl.zig`), which is started by it
//! and holds itself to the same. Nothing here knows a project.

const std = @import("std");
const command_error = @import("command_error.zig");

/// What is typed in place of a test's file to begin from nothing.
pub const start_empty = "empty";

/// The most bytes of `repl`'s text: a test's file is at most so long
/// (`check_steps.file_size_max`, which `repl.zig` asserts this is), and a
/// run's text is read as one. Here because the CLI reads a pipe
/// whole before it builds (`cli.zig`, `repl_input_take`), and knows no
/// project.
pub const text_size_max = 1024 * 1024;

/// Whether `start` is something `repl` begins from: `empty`, or a
/// test's file by its name.
pub fn start_known(start: []const u8) bool {
    if (std.mem.eql(u8, start, start_empty)) return true;
    return std.mem.endsWith(u8, start, ".test") and start[0] != '-';
}

/// `repl` at a terminal waits for a prompt that is not built.
pub fn terminal_refuse(stderr: anytype) !void {
    try command_error.write(stderr, .repl_terminal, "`repl` has no prompt yet, and standard " ++
        "input is a terminal\n" ++
        "  = why: the steps are read from standard input, to its end, and " ++
        "nothing would say when a typed step was played\n" ++
        "  = help: send the steps through a pipe or from a file: `echo 'ann GET /' | kissly " ++
        "repl empty`, `kissly repl empty < steps.txt`. A test's file alone: `kissly repl " ++
        "tests/<name>.test < /dev/null`\n", .{});
}

const testing = std.testing;

test "repl command: a terminal is refused in the one shape, with how to send steps" {
    var said: std.ArrayListUnmanaged(u8) = .empty;
    defer said.deinit(testing.allocator);

    try terminal_refuse(said.writer(testing.allocator));
    try testing.expect(std.mem.startsWith(u8, said.items, "error[repl_terminal]: `repl` has " ++
        "no prompt yet, and standard input is a terminal\n"));
    try testing.expect(std.mem.indexOf(u8, said.items, "kissly repl empty < steps.txt") != null);
    try testing.expect(std.mem.indexOf(u8, said.items, "  = help: ") != null);
}

test "repl command: what `repl` begins from" {
    try testing.expect(start_known("empty"));
    try testing.expect(start_known("tests/hold.test"));
    try testing.expect(start_known("./a.test"));
    const unknown = [_][]const u8{ "dev", "tests/hold", "--x.test", "3f9a0c51", "Empty", "a.txt" };
    for (unknown) |no| {
        try testing.expect(!start_known(no));
    }
}
