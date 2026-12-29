//! `start`, and where the server listens: what only the person who starts
//! it can say is asked for all at once, and a server is reached on the
//! address it was given and on no other.
//!
//! Imported by `integration_tests.zig`, and so in its binary: the real
//! server, on the machine's own loopback addresses.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const testing = std.testing;
const Site = @import("integration_tests_data.zig").Site;

/// No machine has it: it is for documents (RFC 5737).
const address_other = "203.0.113.1";
const page = "GET /products HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n";

test "start: no data folder, address or key: each is said, all in one go" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const data_words = "error[data_missing]: start needs --data=<folder>, the folder the site's " ++
        "data is in\n";
    const address_words =
        "error[address_missing]: start needs --address=<ip>, the address the server listens " ++
        "on\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: who can reach the server past your proxy, without https, follows from it, so " ++
        "it is yours to say\n" ++
        "  = help: recommended: --address=127.0.0.1, with the proxy on the same machine. In a " ++
        "container: --address=0.0.0.0, with its port published only to the proxy. With the " ++
        "proxy on another machine: this machine's private address, as --address=10.0.0.5\n";
    const key_words = "error[secret_key_missing]: the server has no secret key: SECRET_KEY is " ++
        "not set\n";
    const data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder});
    try site.expect_refused(&.{ "start", "--port=0", data }, address_words);

    site.env.remove("SECRET_KEY");
    const all = try site.expect_run(&.{ "start", "--port=0" }, 1);
    try testing.expect(std.mem.startsWith(u8, all, data_words));
    const address_at = std.mem.indexOf(u8, all, address_words) orelse return missing(all);
    const key_at = std.mem.indexOf(u8, all, key_words) orelse return missing(all);
    try testing.expect(address_at < key_at);
    try testing.expectEqual(3, std.mem.count(u8, all, "error["));

    // With --development only the folder is asked for.
    const alone = try site.expect_run(&.{ "start", "--port=0", "--development" }, 1);
    try testing.expect(std.mem.startsWith(u8, alone, data_words));
    try testing.expectEqual(1, std.mem.count(u8, alone, "error["));
}

fn missing(said: []const u8) error{TestUnexpectedResult} {
    std.debug.print("\nnot all were said:\n{s}\n", .{said});
    return error.TestUnexpectedResult;
}

test "start: --address that is no IP address, or not the machine's, is refused" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder});
    for ([_][]const u8{ "localhost", "127.0.0.1:3000", "[::1]" }) |name| {
        const address = try std.fmt.allocPrint(site.arena(), "--address={s}", .{name});
        try site.expect_refused(&.{ "start", address, "--port=0", data }, try std.fmt.allocPrint(
            site.arena(),
            "error[address_invalid]: --address={s} is not an IP address\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: the server listens on the address it is given. A name can lead to " ++
                "several, and to another one tomorrow; the port is --port's\n" ++
                "  = help: --address=127.0.0.1 or --address=::1 is this machine only, 0.0.0.0 " ++
                "every address of it, and :: every one with IPv6\n",
            .{name},
        ));
    }
    try site.expect_refused(
        &.{ "start", "--address=" ++ address_other, "--port=0", data },
        "error[address_not_here]: " ++ address_other ++ " is not an address of this machine\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a server listens on an address its own machine has\n" ++
            "  = help: `ip address` lists them. A public address often belongs to the " ++
            "provider's router, and the machine has a private one\n",
    );
}

test "start: a server is reached on its address and on no other, and has its port alone" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder});
    // Every 127.x address is the machine's own: another "network" of it.
    try serve(&site, &.{ "start", "--address=127.0.0.1", "--port=0", data });
    try testing.expect(try reached(site.port, "127.0.0.1"));
    try testing.expect(!try reached(site.port, "127.0.0.2"));

    // Its shared memory and sockets are named by its port: a second
    // server on that port of another address would take them.
    var other: Site = undefined;
    try other.init(null);
    defer other.deinit();

    const port = try std.fmt.allocPrint(site.arena(), "--port={d}", .{site.port});
    const other_data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{other.folder});
    const taken = try other.expect_run(
        &.{ "start", "--address=127.0.0.2", port, other_data },
        1,
    );
    try testing.expect(std.mem.indexOf(u8, taken, try std.fmt.allocPrint(
        site.arena(),
        "error[port_in_use]: port {d} is already in use\n",
        .{site.port},
    )) != null);
    try testing.expect(try reached(site.port, "127.0.0.1"));
    try said_listening(&site, "127.0.0.1:{d}, which only this machine reaches: a container, or " ++
        "a proxy on another machine, needs another --address\n");

    try serve(&site, &.{ "start", "--address=0.0.0.0", "--port=0", data });
    try testing.expect(try reached(site.port, "127.0.0.2"));
    try said_listening(&site, "0.0.0.0:{d}: every address of the machine\n");

    // A development server's own.
    try serve(&site, &.{ "start", "--development", "--port=0", data });
    try testing.expect(try reached(site.port, "127.0.0.1"));
    try testing.expect(!try reached(site.port, "127.0.0.2"));
    try said_listening(&site, "127.0.0.1:{d}, which only this machine reaches: --development, " ++
        "and no --address\n");

    if (!ipv6_there()) return;
    try serve(&site, &.{ "start", "--address=::1", "--port=0", data });
    try testing.expect(try reached(site.port, "::1"));
    try testing.expect(!try reached(site.port, "127.0.0.1"));
    try said_listening(&site, "[::1]:{d}, which only this machine reaches: a container, or a " ++
        "proxy on another machine, needs another --address\n");

    try serve(&site, &.{ "start", "--address=::", "--port=0", data });
    try testing.expect(try reached(site.port, "::1"));
    try testing.expect(try reached(site.port, "127.0.0.2"));
    try said_listening(&site, "[::]:{d}: every address of the machine\n");
}

test "start: what it was not told is said, with the flag that changes it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder});
    try serve(&site, &.{
        "start", "--development", "--port=0", data, "--log=debug", "--failures=inputs",
    });
    try said_once(try site.kill_said(), &.{
        ": log: debug (--log)\n",
        ": trace: none (--trace)\n",
        " MB; what users sent with them is kept too (--failures)\n",
    });
}

test "start: a site says where its data is, what is kept and where it listens, and no more" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder});
    const site_start = [_][]const u8{ "start", "--address=127.0.0.1", "--port=0", data };
    try serve(&site, &site_start);
    const listening = "listening on 127.0.0.1:{d}, which only this machine reaches: a " ++
        "container, or a proxy on another machine, needs another --address\n";
    const version = try site.expect_run(&.{"--version"}, 0);
    const kept = "info(failure_record): {0s}/tiger_web.db.failures: " ++
        "the newest 256 failures are kept (failures_max in .tigerweb), in 130 MB; what " ++
        "users sent with them is not kept (--failures)\n" ++
        "info(main): {1s}" ++
        "info(main): data: {0s}\n";
    try testing.expectEqualStrings(
        try std.mem.concat(site.arena(), u8, &.{
            try std.fmt.allocPrint(site.arena(), kept, .{ site.folder, version }),
            try std.fmt.allocPrint(site.arena(), listening, .{site.port}),
        }),
        try site.kill_said(),
    );
    // A deployment that waits for the line does not wait in vain.
    try serve(&site, &(site_start ++ [_][]const u8{"--log=warn"}));
    try testing.expectEqualStrings(
        try std.fmt.allocPrint(site.arena(), listening, .{site.port}),
        try site.kill_said(),
    );
}

fn said_once(said: []const u8, lines: []const []const u8) !void {
    errdefer std.debug.print("\n{s}\n", .{said});
    for (lines) |line| {
        errdefer std.debug.print("\nnot said once: {s}\n", .{line});
        try testing.expectEqual(1, std.mem.count(u8, said, line));
    }
}

fn serve(site: *Site, arguments: []const []const u8) !void {
    assert(site.server == null);
    var server = std.process.Child.init(try site.command(arguments), testing.allocator);
    server.env_map = &site.env;
    server.stdout_behavior = .Pipe;
    server.stderr_behavior = .Pipe;
    try server.spawn();
    site.server = server;
    var port: [6]u8 = undefined;
    const size = try server.stdout.?.read(&port);
    if (size == 0) {
        std.debug.print("refused:\n{s}\n", .{try site.ended()});
        return error.TestUnexpectedResult;
    }
    site.port = try std.fmt.parseInt(u16, std.mem.trim(u8, port[0..size], "\n"), 10);
}

/// Whether a page comes from `port` on `ip`.
fn reached(port: u16, ip: []const u8) !bool {
    const address = try std.net.Address.parseIp(ip, port);
    const stream = std.net.tcpConnectToAddress(address) catch |err| switch (err) {
        error.ConnectionRefused => return false,
        else => return err,
    };
    defer stream.close();

    try stream.writeAll(page);
    var buffer: [4096]u8 = undefined;
    const size = try stream.read(&buffer);
    try testing.expect(std.mem.startsWith(u8, buffer[0..size], "HTTP/1.1 200"));
    return true;
}

/// Kill the server: its log says where it listens, once.
fn said_listening(site: *Site, comptime where: []const u8) !void {
    const said = try site.kill_said();
    const line = try std.fmt.allocPrint(site.arena(), "listening on " ++ where, .{site.port});
    errdefer std.debug.print("\nnot said: {s}\n{s}\n", .{ line, said });
    try testing.expectEqual(1, std.mem.count(u8, said, "listening on "));
    try testing.expectEqual(1, std.mem.count(u8, said, line));
}

fn ipv6_there() bool {
    const address = std.net.Address.parseIp6("::1", 0) catch unreachable;
    var server = address.listen(.{}) catch return false;
    server.deinit();
    return true;
}
