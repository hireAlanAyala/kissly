//! The command that runs a site, as it is said to the person at the
//! terminal: by `create`, by `restore`, and by a start that was given no
//! command for the project's handlers. One that is pasted has to work, so
//! it is whole: the program by the name it was run by (on a server there
//! is no `tiger-web` in the PATH, only the project's own), and the
//! command after `--`, without which every page fails.

const std = @import("std");
const assert = std.debug.assert;

const App = @import("app.zig");
const sidecar_script = @import("framework/server_processes.zig").sidecar_script_typescript;

pub const StartCommand = struct {
    program: []const u8,
    data: []const u8,
    /// With the command that runs a TypeScript project's handlers.
    handlers: bool,

    pub fn init(data: []const u8, handlers: bool) StartCommand {
        assert(data.len > 0);
        return .{
            .program = if (std.os.argv.len == 0) "tiger-web" else std.mem.span(std.os.argv[0]),
            .data = data,
            .handlers = handlers,
        };
    }

    pub fn format(
        command: StartCommand,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        try word_write(writer, command.program);
        try writer.writeAll(" start --address=127.0.0.1 --port=3000 --data=");
        try word_write(writer, command.data);
        if (!command.handlers) return;
        try writer.writeAll(" -- sh -c 'exec node --import tsx " ++ sidecar_script ++
            " \"$SHM\" \"$SOCK\"'");
    }
};

/// The last words of `create` and of `restore`: how the site is run. The
/// command is a line of its own, the last.
pub fn after_write(writer: anytype, folder: []const u8, key: enum { new, kept }) !void {
    try writer.writeAll(switch (key) {
        .new => "To run the site on it, in the project's folder, with a key of 32 bytes in " ++
            "SECRET_KEY (once: `openssl rand -hex 16` makes one, to keep):\n",
        .kept => "To run the site on it, in the project's folder, with the site's key in " ++
            "SECRET_KEY (with another, everyone is signed out):\n",
    });
    // Handlers in Zig are in the server itself: our own shop, which has
    // nothing to run beside it.
    const handlers = !App.handler_dispatch.has_native_handlers;
    try writer.print("  {}\n", .{StartCommand.init(folder, handlers)});
}

/// `text` as one word of a shell's.
fn word_write(writer: anytype, text: []const u8) !void {
    const plain = for (text) |byte| switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '/', '.', '-', '_', '+', ',', ':', '@', '%' => {},
        else => break false,
    } else text.len > 0;
    if (plain) return writer.writeAll(text);
    try writer.writeByte('\'');
    for (text) |byte| {
        if (byte == '\'') try writer.writeAll("'\\''") else try writer.writeByte(byte);
    }
    try writer.writeByte('\'');
}

test "start command: it is whole, and a folder with a space in its name is one word" {
    const words = "./tigerweb/bin/tiger-web start --address=127.0.0.1 --port=3000 --data=/srv/shop";
    var command: StartCommand = .{
        .program = "./tigerweb/bin/tiger-web",
        .data = "/srv/shop",
        .handlers = false,
    };
    try std.testing.expectFmt(words, "{}", .{command});
    command.handlers = true;
    try std.testing.expectFmt(words ++ " -- sh -c 'exec node --import tsx " ++
        "node_modules/tigerweb-node/src/bin/tigerweb-sidecar.ts \"$SHM\" \"$SOCK\"'", "{}", .{
        command,
    });
    command = .{ .program = "tiger-web", .data = "/srv/my shop's", .handlers = false };
    try std.testing.expectFmt(
        "tiger-web start --address=127.0.0.1 --port=3000 --data='/srv/my shop'\\''s'",
        "{}",
        .{command},
    );
}
