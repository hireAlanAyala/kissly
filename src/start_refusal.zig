//! Why a start is refused for its key, for the folder it is run in, or
//! for its port, in words for the person at the terminal. Each is an
//! ordinary mistake of a first start. What refuses the database's folder
//! and files is in `data_folder.zig`.

const std = @import("std");
const assert = std.debug.assert;
const auth = @import("framework/auth.zig");
const first_start_max_ms = @import("framework/first_start.zig").first_start_max_ms;
const sidecar_script = @import("framework/server_processes.zig").sidecar_script_typescript;

/// The key of a development server that was given none. It is in our
/// source, for everybody to read: whoever has the key of a server signs
/// in to it as anyone.
pub const key_development: *const [auth.key_length]u8 = "tiger-web-dev-default-key-0!!!!!";

pub const KeyRefusal = union(enum) {
    missing,
    known,
    /// How many bytes it has.
    size: usize,
};

/// Why the server does not start with `key`, its `SECRET_KEY`. Null: it
/// does, and with none only as a development server.
pub fn key_refused(key: ?[]const u8, development: bool) ?KeyRefusal {
    const given = key orelse return if (development) null else .missing;
    if (given.len != auth.key_length) return .{ .size = given.len };
    if (!development and std.mem.eql(u8, given, key_development)) return .known;
    return null;
}

/// The key itself is never in the words.
pub fn key_write(writer: anytype, refusal: KeyRefusal) !void {
    comptime assert(auth.key_length == 32);
    const why = "  = why: the server signs with it who is signed in, so whoever knows it can " ++
        "sign in as anyone";
    const help = "  = help: `openssl rand -hex 16` makes one, of 32 bytes. Give it to the " ++
        "server as SECRET_KEY, in its environment, and keep it: with another key everyone is " ++
        "signed out";
    switch (refusal) {
        .missing => try writer.writeAll("error: the server has no secret key: SECRET_KEY is not " ++
            "set\n" ++ why ++ ", and without one it would use a key that is in our source\n" ++
            help ++ ". To try the server on data to be thrown away, start it with " ++
            "--development, which needs none. Nothing was changed\n"),
        .known => try writer.writeAll("error: SECRET_KEY is the key of `tiger-web dev`, which " ++
            "is no secret\n" ++ why ++ ", and this one is in our source\n" ++
            help ++ ". Nothing was changed\n"),
        .size => |size| try writer.print("error: SECRET_KEY has {d} bytes, and has to have 32\n" ++
            why ++ ", and a short one can be guessed\n" ++
            help ++ ". Nothing was changed\n", .{size}),
    }
}

/// Why the command after `--` can never run the project's handlers, from
/// the working directory, where it is run. False: nothing is known
/// against it, and nothing was written. Without this each process of it
/// ended with Node's own error, was started again, and said it again,
/// while every page failed.
pub fn handlers_write(writer: anytype, argv: []const []const u8) !bool {
    if (!sidecar_script_named(argv)) return false;
    const cwd = std.fs.cwd();
    if (cwd.access(sidecar_script, .{})) |_| return false else |err| switch (err) {
        error.FileNotFound => {},
        // It may be there: the command says what is wrong with it.
        else => return false,
    }
    var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder = std.posix.getcwd(&folder_buffer) catch "a folder that was deleted";
    const why = "  = why: the command after -- is run in the folder the server is started in, " ++
        "and there is no " ++ sidecar_script ++ " in it: no page could be answered\n";
    if (cwd.access("tigerweb", .{})) |_| {
        try writer.print("error: the framework's package is not installed in {s}\n" ++ why ++
            "  = help: where the project is built: `npm ci`, and then `tiger-web build src/`, " ++
            "which puts the package in after npm has taken it out. A copy of the built project " ++
            "needs its node_modules too. Nothing was changed\n", .{folder});
    } else |_| {
        try writer.print("error: the server was started in {s}, which is not the folder of a " ++
            "built project\n" ++ why ++
            "  = help: `cd` to the project's folder first, the one with tigerweb and " ++
            "node_modules in it (systemd: WorkingDirectory=). Nothing was changed\n", .{folder});
    }
    return true;
}

/// Whether the command is certain to run the SDK's program from the
/// working directory: `node`, by itself or first in an `sh -c`, with the
/// program's path as it is in the project. Of any other command, which
/// may go to another folder first, nothing is said.
fn sidecar_script_named(argv: []const []const u8) bool {
    assert(argv.len > 0);
    if (argv.len >= 3 and std.mem.eql(u8, argv[0], "sh") and std.mem.eql(u8, argv[1], "-c")) {
        var words = std.mem.tokenizeAny(u8, argv[2], " \t\n");
        const first = words.next() orelse return false;
        const program = if (std.mem.eql(u8, first, "exec")) words.next() orelse "" else first;
        if (!std.mem.eql(u8, std.fs.path.basename(program), "node")) return false;
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, sidecar_script)) return true;
            // The end of the command, or a part of it the shell writes.
            if (std.mem.indexOfAny(u8, word, ";&|<>()$`'\"\\#") != null) return false;
        }
        return false;
    }
    if (!std.mem.eql(u8, std.fs.path.basename(argv[0]), "node")) return false;
    for (argv[1..]) |argument| {
        if (std.mem.eql(u8, argument, sidecar_script)) return true;
    }
    return false;
}

/// Why the server that was started stops: no process of its handlers was
/// ready in the time a start has (`first_start.zig`). `kept` is the last
/// one that failed (`Supervisor.FailureKept`), null when none ended. What
/// the handlers said comes last, as they said it. Not "nothing was
/// changed": the migrations were applied.
pub fn handlers_late_write(writer: anytype, argv: []const []const u8, kept: anytype) !void {
    try writer.print("error: the server stopped, because your handlers were not ready {d} s " ++
        "after its start\n", .{first_start_max_ms / std.time.ms_per_s});
    const failure = kept orelse return writer.writeAll(
        "  = why: without them it can answer no page. Their process runs, and has not said " ++
            "that it is ready\n" ++
            "  = help: code outside a handler file's functions holds them up, as one that " ++
            "waits for a connection: move it into a worker. The time is a fixed limit\n",
    );
    if (failure.reason()) |reason| {
        return writer.print("  = why: without them it can answer no page. They were started " ++
            "again and again, and ended the last time with the error below\n" ++
            "  = help: correct it, then start the server again\n{s}\n", .{reason});
    }
    try writer.writeAll("  = why: without them it can answer no page. Their command `");
    for (argv, 0..) |argument, index| {
        if (index > 0) try writer.writeByte(' ');
        try writer.writeAll(argument);
    }
    try writer.print("` {}, the last time it was started\n" ++
        "  = help: run the command by hand in this folder: what stops it is said there, or " ++
        "above\n", .{failure.exit});
}

/// Why the server cannot listen on `port`. False when the error is not
/// one that is known here, and nothing was written.
pub fn port_write(writer: anytype, err: anyerror, port: u16) !bool {
    switch (err) {
        error.AddressInUse => try writer.print(
            "error: port {d} is already in use\n" ++
                "  = why: another program listens on it, most often another `tiger-web`: " ++
                "`ss -ltnp 'sport = :{d}'` names it\n" ++
                "  = help: stop that one, or take another port: --port={d}\n",
            .{ port, port, if (port == std.math.maxInt(u16)) port - 1 else port + 1 },
        ),
        error.AccessDenied => try writer.print(
            "error: this user may not listen on port {d}\n" ++
                "  = why: the ports below 1024 are the system's\n" ++
                "  = help: take one above, as --port=3000, and let the proxy in front " ++
                "listen on {d}\n",
            .{ port, port },
        ),
        else => return false,
    }
    return true;
}

test "start refusal: a port that is taken names itself, what holds it, and another" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    try std.testing.expect(try port_write(text.writer(), error.AddressInUse, 3000));
    try std.testing.expectEqualStrings(
        "error: port 3000 is already in use\n" ++
            "  = why: another program listens on it, most often another `tiger-web`: " ++
            "`ss -ltnp 'sport = :3000'` names it\n" ++
            "  = help: stop that one, or take another port: --port=3001\n",
        text.items,
    );
    text.clearRetainingCapacity();
    try std.testing.expect(try port_write(text.writer(), error.AddressInUse, 65_535));
    try std.testing.expect(std.mem.indexOf(u8, text.items, "--port=65534\n") != null);
    text.clearRetainingCapacity();
    try std.testing.expect(!try port_write(text.writer(), error.SystemResources, 3000));
    try std.testing.expectEqual(@as(usize, 0), text.items.len);
}

test "start refusal: handlers that were not ready in time, their own error last" {
    const Kept = struct {
        said: ?[]const u8,
        exit: @import("framework/supervisor.zig").Exit = .{ .exited = 7 },

        fn reason(kept: @This()) ?[]const u8 {
            return kept.said;
        }
    };
    const first = "error: the server stopped, because your handlers were not ready 30 s after " ++
        "its start\n  = why: without them it can answer no page. ";
    const argv = [_][]const u8{ "node", "handlers.js" };
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    const said = "error: a handler file threw as it loaded: Error: no\n  --> src/a.ts:1:1";
    try handlers_late_write(text.writer(), &argv, @as(?Kept, .{ .said = said }));
    try std.testing.expect(std.mem.startsWith(u8, text.items, first ++ "They were started"));
    try std.testing.expect(std.mem.endsWith(u8, text.items, "\n" ++ said ++ "\n"));
    text.clearRetainingCapacity();
    try handlers_late_write(text.writer(), &argv, @as(?Kept, .{ .said = null }));
    try std.testing.expect(std.mem.startsWith(u8, text.items, first ++ "Their command " ++
        "`node handlers.js` exited with"));
    text.clearRetainingCapacity();
    try handlers_late_write(text.writer(), &argv, @as(?Kept, null));
    try std.testing.expect(std.mem.startsWith(u8, text.items, first ++ "Their process runs"));
}

test "start refusal: a key that is missing, known or of another size, and never its text" {
    const key = "0123456789abcdef0123456789abcdef";
    try std.testing.expectEqual(null, key_refused(key, false));
    try std.testing.expectEqual(null, key_refused(key, true));
    try std.testing.expectEqual(null, key_refused(null, true));
    try std.testing.expectEqual(null, key_refused(key_development, true));
    try std.testing.expectEqual(KeyRefusal.missing, key_refused(null, false).?);
    try std.testing.expectEqual(KeyRefusal.known, key_refused(key_development, false).?);
    for ([_]bool{ true, false }) |development| {
        for ([_]usize{ 0, 31 }) |size| {
            const refusal = key_refused(key[0..size], development).?;
            try std.testing.expectEqual(KeyRefusal{ .size = size }, refusal);
        }
        const refusal = key_refused(key ++ "0", development).?;
        try std.testing.expectEqual(KeyRefusal{ .size = 33 }, refusal);
    }
    const refusals = [_]KeyRefusal{ .missing, .known, .{ .size = 5 } };
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    for (refusals) |refusal| try key_write(text.writer(), refusal);
    try std.testing.expectEqual(null, std.mem.indexOf(u8, text.items, key_development));
    try std.testing.expectEqual(3, std.mem.count(u8, text.items, "`openssl rand -hex 16`"));
    try std.testing.expect(std.mem.indexOf(u8, text.items, "has 5 bytes") != null);
}

test "start refusal: only a command that is certain to run the SDK's program from here" {
    const line = @import("framework/server_processes.zig").start_line_typescript;
    const certain = [_][]const u8{
        line,
        line["exec ".len..],
        "exec /usr/bin/node --max-old-space-size=512 " ++ sidecar_script ++ " \"$SHM\"",
    };
    for (certain) |script| {
        try std.testing.expect(sidecar_script_named(&.{ "sh", "-c", script }));
    }
    const direct = [_][]const u8{ "node", "--import", "tsx", sidecar_script, "shm", "sock" };
    try std.testing.expect(sidecar_script_named(&direct));

    const others = [_][]const u8{
        "",
        "cd /srv/shop && " ++ line,
        "exec env -C /srv/shop node --import tsx " ++ sidecar_script,
        "node setup.js; cd /srv/shop; exec node " ++ sidecar_script,
        "node setup.js && cd /srv/shop && node " ++ sidecar_script,
        "exec node --import tsx /srv/shop/" ++ sidecar_script,
        "exec ./start.sh",
    };
    for (others) |script| {
        try std.testing.expect(!sidecar_script_named(&.{ "sh", "-c", script }));
    }
    try std.testing.expect(!sidecar_script_named(&.{"./start.sh"}));
}
