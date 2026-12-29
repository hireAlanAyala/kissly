//! Packed files on a real server (`framework/server_packs.zig`,
//! `pack_start.zig`): an upload over HTTP into the folder of a development
//! server, a save that names it, the same after a restart; and what a start
//! refuses. Part of `integration_tests.zig`, and run with it.
//!
//! A bucket is tried in `pack_start.zig`'s tests, against the provider of
//! ours that misbehaves: a server trusts the system's certificates alone,
//! and that provider has none of them.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const Shell = @import("shell.zig");
const pack_name = @import("framework/pack_name.zig");
const pack_store = @import("framework/pack_store.zig");

const server_exe: []const u8 = @import("test_options").tiger_web_packs_exe;

/// A server with a folder of its own, its log in a file beside it.
const Server = struct {
    shell: *Shell,
    data: []const u8,
    log_path: []const u8,
    child: ?std.process.Child = null,
    port: u16 = 0,

    fn init(shell: *Shell, name: []const u8) !Server {
        try std.fs.cwd().makePath("./.zig-cache/tmp");
        const suffix = std.fmt.bytesToHex(std.mem.toBytes(std.crypto.random.int(u32)), .lower);
        const data = try shell.fmt("./.zig-cache/tmp/tiger-web-packs-{s}-{s}", .{ name, suffix });
        return .{ .shell = shell, .data = data, .log_path = try shell.fmt("{s}.log", .{data}) };
    }

    fn deinit(server: *Server) void {
        server.stop();
        std.fs.cwd().deleteTree(server.data) catch {};
        std.fs.cwd().deleteFile(server.log_path) catch {};
    }

    /// Until it listens.
    fn start(server: *Server, comptime flags: []const u8) !void {
        const command = try server.shell.fmt("{s} start --port=0 --data={s} " ++ flags, .{
            server_exe,
            server.data,
        });
        try server.start_command(command);
    }

    /// The same, by a command that is whole.
    fn start_command(server: *Server, command: []const u8) !void {
        assert(server.child == null);
        const port_path = try server.shell.fmt("{s}.port", .{server.data});
        defer std.fs.cwd().deleteFile(port_path) catch {};

        const script = try server.shell.fmt("exec {s} > {s} 2>> {s}", .{
            command,
            port_path,
            server.log_path,
        });
        server.child = try server.shell.spawn(.{}, "sh -c {script}", .{ .script = script });
        for (0..1500) |_| {
            const arena = server.shell.arena.allocator();
            const text = std.fs.cwd().readFileAlloc(arena, port_path, 16) catch "";
            if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
                server.port = try std.fmt.parseInt(u16, text[0..end], 10);
                return;
            }
            std.time.sleep(10 * std.time.ns_per_ms);
        }
        std.debug.print("\nthe server never listened, and said:\n{s}\n", .{try server.said()});
        return error.ServerNeverListened;
    }

    /// As a machine that dies does it.
    fn stop(server: *Server) void {
        var child = server.child orelse return;
        _ = std.posix.kill(child.id, std.posix.SIG.KILL) catch {};
        _ = child.wait() catch {};
        server.child = null;
    }

    fn said(server: *Server) ![]const u8 {
        return std.fs.cwd().readFileAlloc(server.shell.arena.allocator(), server.log_path, 1 << 20);
    }

    const Reply = struct { body: []const u8, cookie: ?[]const u8 };

    /// One request on a connection of its own, and its answer, a page's.
    fn ask(
        server: *Server,
        method: []const u8,
        path: []const u8,
        headers: []const u8,
        body: []const u8,
    ) !Reply {
        const whole = try server.ask_whole(method, path, headers, body);
        try std.testing.expect(std.mem.startsWith(u8, whole, "HTTP/1.1 200 OK\r\n"));
        const end = std.mem.indexOf(u8, whole, "\r\n\r\n") orelse return error.AnswerCut;
        const cookie_name = "Set-Cookie: ";
        const reply: Reply = .{ .body = whole[end + 4 ..], .cookie = null };
        const at = std.mem.indexOf(u8, whole[0..end], cookie_name) orelse return reply;
        var parts = std.mem.splitScalar(u8, whole[at + cookie_name.len .. end], ';');
        return .{ .body = reply.body, .cookie = parts.first() };
    }

    /// The same, its answer as it came.
    fn ask_whole(
        server: *Server,
        method: []const u8,
        path: []const u8,
        headers: []const u8,
        body: []const u8,
    ) ![]const u8 {
        const arena = server.shell.arena.allocator();
        const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, server.port);
        const stream = try std.net.tcpConnectToAddress(address);
        defer stream.close();

        try stream.writer().print("{s} {s} HTTP/1.1\r\nHost: localhost\r\n{s}" ++
            "Content-Length: {d}\r\nConnection: close\r\n\r\n", .{
            method, path, headers, body.len,
        });
        try stream.writeAll(body);
        return stream.reader().readAllAlloc(arena, pack_store.size_max + (1 << 16));
    }

    const Said = struct { put: []const u8 = "", pass: []const u8 = "", name: []const u8 = "" };

    fn ask_json(server: *Server, path: []const u8, cookie: []const u8, body: []const u8) !Said {
        const headers = try server.shell.fmt("{s}Content-Type: application/json\r\n", .{cookie});
        const reply = try server.ask("POST", path, headers, body);
        const arena = server.shell.arena.allocator();
        return std.json.parseFromSliceLeaky(Said, arena, reply.body, .{
            .ignore_unknown_fields = true,
        });
    }
};

test "packs: the largest file, into a development server's folder, saved, and after a restart" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var server = try Server.init(shell, "folder");
    defer server.deinit();

    try server.start("--development");
    // The visitor's cookie, which every page has by the time it uploads.
    const cookie = try visit(&server);

    const bytes = try std.testing.allocator.alloc(u8, pack_store.size_max);
    defer std.testing.allocator.free(bytes);

    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    prng.random().bytes(bytes);

    const done_body, const done = try upload(&server, cookie, bytes, .public);
    try expect_seen(&server, done.name, bytes);

    // The file is there, whole, and nothing beside it.
    const folder_path = try shell.fmt("{s}/tiger_web.db.packs", .{server.data});
    var folder = try std.fs.cwd().openDir(folder_path, .{ .iterate = true });
    defer folder.close();

    var entries = folder.iterate();
    const entry = (try entries.next()).?;
    const kept = try folder.readFileAlloc(std.testing.allocator, entry.name, bytes.len + 1);
    defer std.testing.allocator.free(kept);

    try std.testing.expectEqualSlices(u8, bytes, kept);
    try std.testing.expectEqual(null, try entries.next());

    try save(&server, cookie, "11112222333344445555666677778888", done.name);
    try expect_claims(&server, 1);

    // The key is the database's: after a restart the name is a name still.
    server.stop();
    try server.start("--development");
    const again = try server.ask_json("/kissly-pack/done", cookie, done_body);
    try std.testing.expectEqualStrings(done.name, again.name);

    // That a row has it is known still too: a second save, which copies the
    // name from no row that was read, is refused.
    const refused = try save_ask(
        &server,
        cookie,
        "11112222333344445555666677779999",
        done.name,
    );
    try std.testing.expect(std.mem.indexOf(u8, refused, "data-tiger-web-failure") != null);
    try std.testing.expect(std.mem.indexOf(u8, refused, "pack_not_read") != null);
    try expect_seen(&server, done.name, bytes);
    try expect_claims(&server, 1);
    try std.testing.expect(std.mem.indexOf(u8, try server.said(), "error(") == null);
}

fn visit(server: *Server) ![]const u8 {
    const page = try server.ask("GET", "/products", "", "");
    return server.shell.fmt("Cookie: {s}\r\n", .{page.cookie.?});
}

/// As a page does it. What "done" said, and what was asked.
fn upload(
    server: *Server,
    cookie: []const u8,
    bytes: []const u8,
    kind: pack_name.Kind,
) !struct { []const u8, Server.Said } {
    const shell = server.shell;
    const ask = try shell.fmt("{{\"size\":{d},\"type\":\"image/png\",\"public\":{}}}", .{
        bytes.len, kind == .public,
    });
    const pass = try server.ask_json("/kissly-pack", cookie, ask);
    const put_headers = "Content-Type: image/png\r\nContent-Encoding: identity\r\n" ++
        "If-None-Match: *\r\n";
    _ = try server.ask("PUT", pass.put, put_headers, bytes);
    const done_body = try shell.fmt("{{\"pass\":\"{s}\"}}", .{pass.pass});
    const done = try server.ask_json("/kissly-pack/done", cookie, done_body);
    try std.testing.expect(std.mem.startsWith(u8, done.name, pack_name.prefix));
    return .{ done_body, done };
}

/// The value of a header of `whole`, once in it.
fn header(whole: []const u8, comptime name: []const u8) ![]const u8 {
    const end = std.mem.indexOf(u8, whole, "\r\n\r\n") orelse return error.AnswerCut;
    const line = "\r\n" ++ name ++ ": ";
    try std.testing.expectEqual(1, std.mem.count(u8, whole[0..end], line));
    const at = std.mem.indexOf(u8, whole, line).? + line.len;
    return whole[at..std.mem.indexOfPos(u8, whole, at, "\r\n").?];
}

/// By its name alone, with no cookie: sent on to the store, and from there
/// its bytes.
fn expect_seen(server: *Server, name: []const u8, bytes: []const u8) !void {
    const sent_on = try server.ask_whole("GET", name, "", "");
    try std.testing.expect(std.mem.startsWith(u8, sent_on, "HTTP/1.1 302 Found\r\n"));
    const kept = try header(sent_on, "Cache-Control");
    try std.testing.expectEqualStrings("public, max-age=86400", kept);
    const address = try header(sent_on, "Location");
    const file = try server.ask_whole("GET", address, "", "");
    try std.testing.expect(std.mem.startsWith(u8, file, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expectEqualStrings("image/png", try header(file, "Content-Type"));
    try std.testing.expect(std.mem.endsWith(u8, file, bytes));
    const head_size = file.len - bytes.len;
    try std.testing.expect(std.mem.endsWith(u8, file[0..head_size], "\r\n\r\n"));

    const head = try server.ask_whole("HEAD", address, "", "");
    try std.testing.expectEqualStrings(file[0..head_size], head);
    // An address somebody changed is none.
    const changed = try server.shell.fmt("{s}0", .{address[0 .. address.len - 1]});
    if (std.mem.eql(u8, changed, address)) return;
    try expect_no_file(server, changed);
}

fn expect_no_file(server: *Server, path: []const u8) !void {
    const nothing = try server.ask("GET", path, "", "");
    const unmapped = try server.ask("GET", "/no-such-page", "", "");
    try std.testing.expectEqualStrings(unmapped.body, nothing.body);
}

test "packs: a private file is seen by nobody who has its name, and dev says why" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var server = try Server.init(shell, "private");
    defer server.deinit();

    try server.start("--development");
    const cookie = try visit(&server);
    _, const done = try upload(&server, cookie, "a secret", .private);
    try expect_no_file(&server, done.name);
    // Nor by whoever sent it: a name is all that is asked.
    const again = try server.ask_whole("GET", done.name, cookie, "");
    try std.testing.expect(std.mem.indexOf(u8, again, "a secret") == null);
    try std.testing.expect(std.mem.indexOf(u8, again, "Location") == null);
    const why = "is a private file, so its name is no address";
    try std.testing.expect(std.mem.indexOf(u8, try server.said(), why) != null);

    // A file of no bytes is a file.
    _, const empty = try upload(&server, cookie, "", .public);
    try expect_seen(&server, empty.name, "");

    // Several requests on one connection, a file among them.
    _, const public = try upload(&server, cookie, "seen by all", .public);
    const address = try header(try server.ask_whole("GET", public.name, "", ""), "Location");
    const connection = try std.net.tcpConnectToAddress(
        std.net.Address.initIp4(.{ 127, 0, 0, 1 }, server.port),
    );
    defer connection.close();

    const line = "GET {s} HTTP/1.1\r\nHost: localhost\r\n";
    try connection.writer().print(line ++ "\r\n" ++ line ++ "\r\n" ++ line ++
        "Connection: close\r\n\r\n", .{ address, public.name, address });
    const arena = shell.arena.allocator();
    const all = try connection.reader().readAllAlloc(arena, 1 << 16);
    try std.testing.expectEqual(2, std.mem.count(u8, all, "seen by all"));
    try std.testing.expectEqual(1, std.mem.count(u8, all, "302 Found"));
}

fn save(server: *Server, cookie: []const u8, id: []const u8, name: []const u8) !void {
    const page = try save_ask(server, cookie, id, name);
    if (std.mem.indexOf(u8, page, "data-tiger-web-failure") != null) {
        std.debug.print("\nnot saved:\n{s}\n{s}\n", .{ page, try server.said() });
        return error.NotSaved;
    }
}

/// The shop's own action, with the name in a text of it. The page it answers.
fn save_ask(
    server: *Server,
    cookie: []const u8,
    id: []const u8,
    name: []const u8,
) ![]const u8 {
    const body = try server.shell.fmt("{{\"id\":\"{s}\",\"name\":\"a poster\"," ++
        "\"description\":\"{s}\",\"price_cents\":100,\"inventory\":1,\"active\":true}}", .{
        id, name,
    });
    const headers = try server.shell.fmt("{s}Content-Type: application/json\r\n", .{cookie});
    const reply = try server.ask("POST", "/products", headers, body);
    return reply.body;
}

/// The files that the server's own table says are saved: read by a copy,
/// as an operator would.
fn expect_claims(server: *Server, expected: u32) !void {
    const db = try server.shell.fmt("{s}/tiger_web.db", .{server.data});
    const bytes = try std.fs.cwd().readFileAlloc(server.shell.arena.allocator(), db, 64 << 20);
    const wal = std.fs.cwd().readFileAlloc(
        server.shell.arena.allocator(),
        try server.shell.fmt("{s}-wal", .{db}),
        64 << 20,
    ) catch "";
    // A key in the store is written nowhere but in that table.
    var found = std.StringHashMap(void).init(server.shell.arena.allocator());
    for ([_][]const u8{ bytes, wal }) |text| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, text, at, pack_name.key_prefix)) |start| {
            at = start + 1;
            if (start > 0 and text[start - 1] == '/') continue;
            const size = pack_name.key_size_max - 1; // Of `.png`.
            if (start + size > text.len) continue;
            if (pack_name.Object.key_read(text[start..][0..size]) == null) continue;
            try found.put(text[start..][0..size], {});
        }
    }
    try std.testing.expectEqual(expected, found.count());
}

test "packs: a start without a bucket is refused, and says what to set" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var server = try Server.init(shell, "refused");
    defer server.deinit();

    try shell.exec("{exe} create --data={data}", .{ .exe = server_exe, .data = server.data });
    const refused = try shell.exec_raw("{exe} start --port=0 --data={data}", .{
        .exe = server_exe,
        .data = server.data,
    });
    try std.testing.expectEqual(1, refused.term.Exited);
    for ([_][]const u8{
        "error[pack_missing]: this application keeps files that people add, and no bucket is set",
        "--pack=https://<endpoint>/<bucket>",
        "error[pack_delete_days_missing]: this application deletes files (pack.delete), and " ++
            "nothing says how long",
        "--pack-delete-days=<days>",
        "error[pack_hour_missing]: this application keeps files, and nothing says how much may " ++
            "be added in an hour",
        "recommended: --pack-hour-site=1GiB --pack-hour-person=256MiB " ++
            "--pack-hour-strangers=512MiB",
        "PACK_KEY_ID",
        "PACK_SECRET",
        // In one go with what every start needs.
        "error[secret_key_missing]: the server has no secret key",
        "error[address_missing]: start needs --address=",
    }) |text| try std.testing.expect(std.mem.indexOf(u8, refused.stderr, text) != null);

    // Another application is told that it needs none.
    const shop_exe: []const u8 = @import("test_options").tiger_web_exe;
    const unused = try shell.exec_raw("{exe} start --development --port=0 --data={data} " ++
        "--pack=https://localhost/shop-files", .{ .exe = shop_exe, .data = server.data });
    try std.testing.expectEqual(1, unused.term.Exited);
    try std.testing.expect(std.mem.indexOf(u8, unused.stderr, "packs no files") != null);
}

test "packs: the command that create prints starts the site, its two blanks filled" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var server = try Server.init(shell, "printed");
    defer server.deinit();

    const created = try shell.exec_raw("{exe} create --data={data}", .{
        .exe = server_exe,
        .data = server.data,
    });
    try std.testing.expectEqual(0, created.term.Exited);
    const said = std.mem.trimRight(u8, created.stdout, "\n");
    const last_line = said[std.mem.lastIndexOfScalar(u8, said, '\n').?..];
    const printed = std.mem.trimLeft(u8, last_line, "\n ");
    // What only the owner knows is left for them, and nothing else is.
    const blanks = [_][2][]const u8{
        .{ "'--pack=https://<endpoint>/<bucket>'", "--pack=https://localhost:1/shop-files" },
        .{ "'--pack-delete-days=<days>'", "--pack-delete-days=30" },
        // A port of the test's own.
        .{ "--port=3000", "--port=0" },
    };
    var command: []const u8 = printed;
    const arena = shell.arena.allocator();
    for (blanks) |blank| {
        try std.testing.expectEqual(1, std.mem.count(u8, command, blank[0]));
        command = try std.mem.replaceOwned(u8, arena, command, blank[0], blank[1]);
    }
    try std.testing.expect(std.mem.indexOfAny(u8, command, "<>") == null);
    try std.testing.expect(std.mem.indexOf(u8, said, "the oldest backup") != null);

    try shell.env.put("PACK_KEY_ID", "KEYID");
    try shell.env.put("PACK_SECRET", "s3cr3t/value");
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    // At this level the log says what the server took.
    try server.start_command(try shell.fmt("{s} --log=debug", .{command}));
    try std.testing.expect(server.port != 0);
    const log = try server.said();
    try std.testing.expect(std.mem.indexOf(u8, log, "kept 30 day(s)") != null);
    // The recommended numbers, which the command had.
    const hour = "in an hour 1024 MiB may be added, 256 MiB by one person and 512 MiB by those";
    try std.testing.expect(std.mem.indexOf(u8, log, hour) != null);
}

test "packs: a bucket out of reach stops no start, and its secret is in no core dump" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var server = try Server.init(shell, "unreached");
    defer server.deinit();

    try shell.exec("{exe} create --data={data}", .{ .exe = server_exe, .data = server.data });
    try shell.env.put("PACK_KEY_ID", "KEYID");
    try shell.env.put("PACK_SECRET", "s3cr3t/value");
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    // Nothing listens on port 1.
    try server.start("--address=127.0.0.1 --pack=https://localhost:1/shop-files " ++
        "--pack-delete-days=30 --pack-hour-site=2GiB --pack-hour-person=16MiB " ++
        "--pack-hour-strangers=2GiB");
    const log = try server.said();
    const warning = "warning: the bucket could not be reached";
    try std.testing.expect(std.mem.indexOf(u8, log, warning) != null);
    try std.testing.expect(std.mem.indexOf(u8, log, "s3cr3t") == null);

    // It gives passes, to the bucket's own address, and takes in no file.
    const pass = try server.ask_json("/kissly-pack", "", "{\"size\":3,\"type\":\"image/png\"," ++
        "\"public\":true}");
    try std.testing.expect(std.mem.startsWith(u8, pass.put, "https://localhost:1/shop-files/"));
    try std.testing.expect(std.mem.indexOf(u8, pass.put, "s3cr3t") == null);

    const arena = shell.arena.allocator();
    const limits_path = try shell.fmt("/proc/{d}/limits", .{server.child.?.id});
    const limits = try std.fs.cwd().readFileAlloc(arena, limits_path, 1 << 16);
    var lines = std.mem.splitScalar(u8, limits, '\n');
    const core = while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Max core file size")) break line;
    } else unreachable;
    var words = std.mem.tokenizeScalar(u8, core["Max core file size".len..], ' ');
    const soft = words.next().?;
    try std.testing.expect(std.mem.eql(u8, soft, "1") or std.mem.eql(u8, soft, "0"));
}
