//! Why a start is refused for its key, for the folder it is run in, or
//! for its port, in words for the person at the terminal. Each is an
//! ordinary mistake of a first start. What refuses the database's folder
//! and files is in `data_folder.zig`.

const std = @import("std");
const assert = std.debug.assert;
const auth = @import("dte/auth.zig");
const first_start_max_ms = @import("dte/first_start.zig").first_start_max_ms;
const secrets = @import("dte/secrets.zig");
const start_error = @import("dte/start_error.zig");
const start_failure = @import("dte/start_failure.zig");
const project_root = @import("project_root.zig");
const product = @import("product.zig");
const project_tools = @import("project_tools.zig");
const script = @import("dte/server_processes.zig").sidecar_script_typescript;

/// The key of a development server that was given none
/// (`auth.key_development`, which says why it is no secret).
pub const key_development = auth.key_development;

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
        .missing => try start_error.write(writer, .secret_key_missing, "the server has no " ++
            "secret key: SECRET_KEY is not set\n" ++
            "  = saved: nothing was changed\n" ++
            why ++ ", and without one it would use a key that is in our source\n" ++
            help ++ ". To try the server on data to be thrown away, start it with " ++
            "--development, which needs none\n", .{}),
        .known => try start_error.write(writer, .secret_key_known, "SECRET_KEY is the key " ++
            "of `kissly dev`, which is no secret\n" ++
            "  = saved: nothing was changed\n" ++
            why ++ ", and this one is in our source\n" ++
            help ++ "\n", .{}),
        .size => |size| try start_error.write(writer, .secret_key_size, "SECRET_KEY has {d} " ++
            "bytes, and has to have 32\n" ++
            "  = saved: nothing was changed\n" ++
            why ++ "{s}\n" ++
            help ++ "\n", .{
            size,
            // `openssl rand -hex 32`, which most programs ask for, writes 64.
            if (size > auth.key_length)
                ". It signs with 32 bytes, so the rest of a longer one would do nothing"
            else
                ", and a short one can be guessed",
        }),
    }
}

/// Why the project's handlers can never run from the working directory.
/// False: nothing is known against it, and nothing was written. Without
/// this each process of them ended with Node's own error, was started
/// again, and said it again, while every page failed. `actions` is the
/// program of a project's Zig actions, and null for one in TypeScript.
pub fn handlers_write(writer: anytype, actions: ?[]const u8) !bool {
    const cwd = std.fs.cwd();
    var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder = std.posix.getcwd(&folder_buffer) catch "a folder that was deleted";
    if (cwd.access(project_root.settings_name, .{})) |_| {} else |_| {
        try start_error.write(writer, .project_missing, "the server was started in {s}, " ++
            "which is not in a project\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: it runs the project's handlers from the project's folder: no page " ++
            "could be answered\n" ++
            "  = help: `cd` to the project's folder first, the one with .framework in it " ++
            "(systemd: WorkingDirectory=)\n", .{folder});
        return true;
    }
    if (actions) |program| {
        if (cwd.access(program, .{})) |_| return false else |_| {}
        try start_error.write(writer, .package_missing, "the program of the project's actions " ++
            "is not beside its server\n" ++
            "  --> {s}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the actions are Zig, which that program runs: no page could be answered\n" ++
            "  = help: `kissly build` makes both. A copy of a built project needs both\n", .{
            program,
        });
        return true;
    }
    if (cwd.access(script, .{})) |_| {} else |_| {
        try start_error.write(writer, .package_missing, "the framework's package is not in " ++
            "{s}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the server runs the project's handlers with " ++ script ++ ", and it " ++
            "is not there: no page could be answered\n" ++
            "  = help: build the project there with `kissly build`, which writes it. A " ++
            "copy of a built project needs all of its framework/\n", .{folder});
        return true;
    }
    if (project_tools.package_missing(folder, product.package)) {
        try start_error.write(writer, .packages_missing, "the project's packages are not in " ++
            "{s}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the handlers import `" ++ product.package ++ "` and the packages of " ++
            "package.json, and they are in no node_modules there: no page could be answered\n" ++
            "  = help: `npm ci`, in the project's folder. A copy of a built project needs " ++
            "its node_modules too\n", .{folder});
        return true;
    }
    return node_write(writer);
}

/// The Node.js that would run the handlers, asked for its version: the one
/// on the server's own PATH, which a service has another of than whoever
/// looks into it. Without this an old one said, at each of its starts, that
/// `node:zlib` has no export named `crc32`, and no word of a version. It
/// costs a start the time Node takes to say it, some hundredths of a
/// second.
fn node_write(writer: anytype) !bool {
    // A few KiB, given back before the server allocates anything.
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const environment = try secrets.project_environment(arena);
    const missing = try project_tools.node_check(arena, &environment) orelse return false;
    try node_refusal_write(writer, missing, environment.get("PATH") orelse "");
    return true;
}

fn node_refusal_write(writer: anytype, missing: project_tools.NodeMissing, path: []const u8) !void {
    switch (missing) {
        .none => try start_error.write(writer, .node_missing, "the server finds no `node` to " ++
            "run your handlers with\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the project's handlers run in Node.js, of version {d} or later: no page " ++
            "could be answered\n" ++
            "  = help: install it where the server finds it, as /usr/bin/node. A service has a " ++
            "PATH of its own, so the `node` of your terminal can be another. Its PATH is {s}. " ++
            "framework/guide/on-the-internet.md has the commands\n", .{
            project_tools.node_major_min, path,
        }),
        .old => |version| try start_error.write(writer, .node_old, "node {s} is too old to run " ++
            "your handlers\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the project's handlers run in Node.js, of version {d} or later: no page " ++
            "could be answered\n" ++
            "  = help: install a newer one where the server finds it, as /usr/bin/node. A " ++
            "service has a PATH of its own, so the `node` of your terminal can be another. Its " ++
            "PATH is {s}. framework/guide/on-the-internet.md has the commands\n", .{
            version, project_tools.node_major_min, path,
        }),
    }
}

/// Why the server that was started stops: no process of its handlers was
/// ready in the time a start has (`first_start.zig`). `kept` is the last
/// one that failed (`Supervisor.FailureKept`), null when none ended. What
/// the handlers said was said whole when they first said it
/// (`Supervisor.failure_keep`), and here in a line. The tables come after
/// the handlers (`docs/internal/decision-start-order.md`), which is what
/// makes going back a change of the link and no restore. Not "nothing was
/// changed": the server made its files, and looked through its log.
pub fn handlers_late_write(writer: anytype, argv: []const []const u8, kept: anytype) !void {
    const first = std.fmt.comptimePrint("the server stopped, because your handlers were not " ++
        "ready {d} s after its start\n" ++
        "  = saved: no table was changed: the version before this one starts on the data as " ++
        "it is\n", .{first_start_max_ms / std.time.ms_per_s});
    const failure = kept orelse return start_error.write(writer, .handlers_late, first ++
        "  = why: without them it can answer no page. Their process runs, and has not said " ++
        "that it is ready\n" ++
        "  = help: code outside a handler file's functions holds them up, as one that waits " ++
        "for a connection: move it into a worker. The time is a fixed limit\n", .{});
    if (failure.reason()) |reason| {
        return start_error.write(writer, .handlers_late, first ++
            "  = cause: {}\n" ++
            "  = why: without them it can answer no page. They were started again and again, " ++
            "and ended the last time with the error said above\n" ++
            "  = help: correct it, then start the server again\n", .{
            start_failure.Summary{ .text = reason },
        });
    }
    try start_error.write(writer, .handlers_late, first ++
        "  = cause: their command `{}` {}, the last time it was started\n" ++
        "  = why: without them it can answer no page\n" ++
        "  = help: run the command by hand in this folder: what stops it is said there, or " ++
        "above\n", .{ Command{ .argv = argv }, failure.exit });
}

const Command = struct {
    argv: []const []const u8,

    pub fn format(command: Command, comptime _: []const u8, _: anytype, writer: anytype) !void {
        for (command.argv, 0..) |argument, index| {
            if (index > 0) try writer.writeByte(' ');
            try writer.writeAll(argument);
        }
    }
};

/// Why the server cannot listen on `port`. False when the error is not
/// one that is known here, and nothing was written.
pub fn port_write(writer: anytype, err: anyerror, port: u16) !bool {
    switch (err) {
        error.AddressInUse => try start_error.write(writer, .port_in_use, "port {d} is already " ++
            "in use\n" ++
            "  = why: another program listens on it, most often another `kissly`: `ss -ltnp " ++
            "'sport = :{d}'` names it\n" ++
            "  = help: stop that one, or take another port: --port={d}\n", .{
            port, port, if (port == std.math.maxInt(u16)) port - 1 else port + 1,
        }),
        error.AccessDenied => try start_error.write(writer, .port_denied, "this user may " ++
            "not listen on port {d}\n" ++
            "  = why: the ports below 1024 are the system's\n" ++
            "  = help: take one above, as --port=3000, and let the proxy in front listen on " ++
            "{d}\n", .{ port, port }),
        else => return false,
    }
    return true;
}

test "start refusal: a port that is taken names itself, what holds it, and another" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    try std.testing.expect(try port_write(text.writer(), error.AddressInUse, 3000));
    try std.testing.expectEqualStrings(
        "error[port_in_use]: port 3000 is already in use\n" ++
            "  = why: another program listens on it, most often another `kissly`: `ss -ltnp " ++
            "'sport = :3000'` names it\n" ++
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

test "start refusal: a node that is not there, or too old, names its version and the PATH" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    const rest = struct {
        fn rest(comptime what: []const u8) []const u8 {
            return "  = saved: nothing was changed\n" ++
                "  = why: the project's handlers run in Node.js, of version 22 or later: no " ++
                "page " ++
                "could be answered\n" ++
                "  = help: install " ++ what ++ " where the server finds it, as " ++
                "/usr/bin/node. A " ++
                "service has a PATH of its own, so the `node` of your terminal can be another. " ++
                "Its PATH is /usr/bin:/bin. framework/guide/on-the-internet.md has the commands\n";
        }
    }.rest;
    try node_refusal_write(text.writer(), .none, "/usr/bin:/bin");
    try std.testing.expectEqualStrings(
        "error[node_missing]: the server finds no `node` to run your handlers " ++
            "with\n" ++ comptime rest("it"),
        text.items,
    );
    text.clearRetainingCapacity();
    try node_refusal_write(text.writer(), .{ .old = "v18.19.1" }, "/usr/bin:/bin");
    try std.testing.expectEqualStrings(
        "error[node_old]: node v18.19.1 is too old to run your " ++
            "handlers\n" ++ comptime rest("a newer one"),
        text.items,
    );
}

test "start refusal: handlers that were not ready in time, their own error last" {
    const Kept = struct {
        said: ?[]const u8,
        exit: @import("dte/supervisor.zig").Exit = .{ .exited = 7 },

        fn reason(kept: @This()) ?[]const u8 {
            return kept.said;
        }
    };
    const first = "error[handlers_late]: the server stopped, because your handlers were not " ++
        "ready 30 s after its start\n" ++
        "  = saved: no table was changed: the version before this one starts on the data as it " ++
        "is\n";
    const argv = [_][]const u8{ "node", "handlers.js" };
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    const said = "error[handlers_threw]: a handler file threw as it loaded: Error: no\n" ++
        "  --> src/a.ts:1:1";
    try handlers_late_write(text.writer(), &argv, @as(?Kept, .{ .said = said }));
    try std.testing.expectEqualStrings(first ++
        "  = cause: error[handlers_threw]: a handler file threw as it loaded: Error: no --> " ++
        "src/a.ts:1:1\n" ++
        "  = why: without them it can answer no page. They were started again and again, and " ++
        "ended the last time with the error said above\n" ++
        "  = help: correct it, then start the server again\n", text.items);
    text.clearRetainingCapacity();
    try handlers_late_write(text.writer(), &argv, @as(?Kept, .{ .said = null }));
    try std.testing.expect(std.mem.startsWith(u8, text.items, first ++
        "  = cause: their command `node handlers.js` exited with"));
    text.clearRetainingCapacity();
    try handlers_late_write(text.writer(), &argv, @as(?Kept, null));
    try std.testing.expect(std.mem.startsWith(u8, text.items, first ++
        "  = why: without them it can answer no page. Their process runs"));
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
    const refusals = [_]KeyRefusal{ .missing, .known, .{ .size = 5 }, .{ .size = 64 } };
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    for (refusals) |refusal| try key_write(text.writer(), refusal);
    try std.testing.expectEqual(null, std.mem.indexOf(u8, text.items, key_development));
    try std.testing.expectEqual(4, std.mem.count(u8, text.items, "`openssl rand -hex 16`"));
    const long = std.mem.indexOf(u8, text.items, "has 64 bytes").?;
    const short = std.mem.indexOf(u8, text.items, "has 5 bytes").?;
    // Why, of each: one that is long is not called easy to guess.
    const guessed = std.mem.indexOf(u8, text.items, "a short one can be guessed").?;
    try std.testing.expect(short < guessed and guessed < long);
    try std.testing.expectEqual(1, std.mem.count(u8, text.items, "a short one can be guessed"));
    try std.testing.expect(std.mem.indexOf(u8, text.items[long..], "would do nothing") != null);
}
