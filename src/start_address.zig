//! The address a server listens on, `start --address`: read, refused when
//! none was given or it is not one, and said once the server listens.
//!
//! There is no default for a server that people reach
//! (`docs/internal/decision-start-address.md`): which address is right
//! follows from where the proxy is, which only the person who starts it
//! knows. A development server that is given none is for its own machine.

const std = @import("std");
const start_error = @import("framework/start_error.zig");
const assert = std.debug.assert;

pub const Refusal = union(enum) {
    missing,
    /// What was given.
    invalid: []const u8,
};

pub const Read = union(enum) { address: std.net.Address, refused: Refusal };

pub fn read(text: ?[]const u8, port: u16, development: bool) Read {
    const given = text orelse {
        if (!development) return .{ .refused = .missing };
        return .{ .address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port) };
    };
    if (std.net.Address.parseIp4(given, port)) |address| {
        return .{ .address = address };
    } else |_| {}
    if (std.net.Address.parseIp6(given, port)) |address| {
        return .{ .address = address };
    } else |_| {}
    return .{ .refused = .{ .invalid = given } };
}

pub fn refusal_write(writer: anytype, refusal: Refusal) !void {
    switch (refusal) {
        .missing => try start_error.write(writer, .address_missing, "start needs " ++
            "--address=<ip>, the address the server listens on\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: who can reach the server past your proxy, without https, follows from " ++
            "it, so it is yours to say\n" ++
            "  = help: recommended: --address=127.0.0.1, with the proxy on the same " ++
            "machine. In a container: --address=0.0.0.0, with its port published only to " ++
            "the proxy. With the proxy on another machine: this machine's private address, " ++
            "as --address=10.0.0.5\n", .{}),
        .invalid => |given| try start_error.write(writer, .address_invalid, "--address={s} " ++
            "is not an IP address\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the server listens on the address it is given. A name can lead to " ++
            "several, and to another one tomorrow; the port is --port's\n" ++
            "  = help: --address=127.0.0.1 or --address=::1 is this machine only, 0.0.0.0 " ++
            "every address of it, and :: every one with IPv6\n", .{given}),
    }
}

/// Why the server cannot listen on `address`. False when the error is not
/// one that is known here, and nothing was written.
pub fn listen_write(writer: anytype, err: anyerror, address: std.net.Address) !bool {
    const ip = Ip{ .address = address };
    switch (err) {
        error.AddressNotAvailable => try start_error.write(writer, .address_not_here, "{} " ++
            "is not an address of this machine\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a server listens on an address its own machine has\n" ++
            "  = help: `ip address` lists them. A public address often belongs to the " ++
            "provider's router, and the machine has a private one\n", .{ip}),
        error.AddressFamilyNotSupported => try start_error.write(writer, .address_ipv6_off, "{} " ++
            "is an IPv6 address, and this machine has IPv6 turned off\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: give an IPv4 one, as --address=127.0.0.1\n", .{ip}),
        else => return false,
    }
    return true;
}

/// Whether only programs of the same machine reach a server on `address`.
fn this_machine_only(address: std.net.Address) bool {
    return switch (address.any.family) {
        std.posix.AF.INET => @as(*const [4]u8, @ptrCast(&address.in.sa.addr))[0] == 127,
        std.posix.AF.INET6 => std.mem.eql(u8, &address.in6.sa.addr, &(.{0} ** 15 ++ .{1})),
        else => unreachable,
    };
}

/// Whether the name `localhost` leads to a server on `address`.
fn localhost(address: std.net.Address) bool {
    return switch (address.any.family) {
        std.posix.AF.INET => address.in.sa.addr == @as(u32, @bitCast([4]u8{ 127, 0, 0, 1 })),
        std.posix.AF.INET6 => this_machine_only(address),
        else => unreachable,
    };
}

fn every_address(address: std.net.Address) bool {
    return switch (address.any.family) {
        std.posix.AF.INET => address.in.sa.addr == 0,
        std.posix.AF.INET6 => std.mem.allEqual(u8, &address.in6.sa.addr, 0),
        else => unreachable,
    };
}

/// The line of a server that listens, and takes its callers: where, and
/// who reaches it there. `given` is false for a development server's own.
pub const Listening = struct {
    address: std.net.Address,
    given: bool,

    pub fn format(
        listening: Listening,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        assert(listening.address.getPort() != 0);
        try writer.print("listening on {}", .{listening.address});
        if (!listening.given) {
            assert(this_machine_only(listening.address));
            return writer.writeAll(", which only this machine reaches: --development, and no " ++
                "--address");
        }
        if (this_machine_only(listening.address)) {
            return writer.writeAll(", which only this machine reaches: a container, or a proxy " ++
                "on another machine, needs another --address");
        }
        if (every_address(listening.address)) try writer.writeAll(": every address of the machine");
    }
};

/// Where `tiger-web dev` says the site is: by the name `localhost` when
/// this machine reaches it so, else by its address.
pub const DevUrl = struct {
    address: std.net.Address,

    pub fn format(
        url: DevUrl,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        if (localhost(url.address) or every_address(url.address)) {
            return writer.print("http://localhost:{d}", .{url.address.getPort()});
        }
        try writer.print("http://{}", .{url.address});
    }
};

/// And who reaches it there.
pub const DevReached = struct {
    address: std.net.Address,

    pub fn format(
        reached: DevReached,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        try writer.writeAll(if (this_machine_only(reached.address))
            "Only this machine reaches it. For a phone, or in a container: --address=0.0.0.0"
        else if (every_address(reached.address))
            "Every machine of your network reaches it, at this machine's address"
        else
            "Whoever reaches that address reaches it");
    }
};

/// The address without its port.
const Ip = struct {
    address: std.net.Address,

    pub fn format(
        ip: Ip,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        var buffer: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{}", .{ip.address}) catch unreachable;
        const end = std.mem.lastIndexOfScalar(u8, text, ':').?;
        try writer.writeAll(std.mem.trim(u8, text[0..end], "[]"));
    }
};

const testing = std.testing;

test "start address: an IP address, IPv4 or IPv6, and nothing else" {
    const good = [_]struct { []const u8, []const u8 }{
        .{ "127.0.0.1", "127.0.0.1:3000" },
        .{ "0.0.0.0", "0.0.0.0:3000" },
        .{ "10.0.0.5", "10.0.0.5:3000" },
        .{ "::1", "[::1]:3000" },
        .{ "::", "[::]:3000" },
    };
    for (good) |case| {
        for ([_]bool{ true, false }) |development| {
            const address = read(case[0], 3000, development).address;
            try testing.expectFmt(case[1], "{}", .{address});
        }
    }
    const bad = [_][]const u8{
        "",          "localhost",  "example.com", "127.0.0.1:3000", "[::1]", "127.1", "256.0.0.1",
        "0.0.0.0/0", " 127.0.0.1", "*",
    };
    for (bad) |text| {
        for ([_]bool{ true, false }) |development| {
            const refused = read(text, 3000, development).refused;
            try testing.expectEqualStrings(text, refused.invalid);
        }
    }
}

test "start address: none given is refused, but for a development server's: its own machine" {
    try testing.expectEqual(Refusal.missing, read(null, 3000, false).refused);
    try testing.expectFmt("127.0.0.1:3000", "{}", .{read(null, 3000, true).address});
}

test "start address: the line says where, and who reaches it" {
    const cases = [_]struct { ?[]const u8, []const u8 }{
        .{ null, "listening on 127.0.0.1:3000, which only this machine reaches: --development, " ++
            "and no --address" },
        .{ "127.0.0.2", "listening on 127.0.0.2:3000, which only this machine reaches: a " ++
            "container, or a proxy on another machine, needs another --address" },
        .{ "::1", "listening on [::1]:3000, which only this machine reaches: a container, or a " ++
            "proxy on another machine, needs another --address" },
        .{ "0.0.0.0", "listening on 0.0.0.0:3000: every address of the machine" },
        .{ "::", "listening on [::]:3000: every address of the machine" },
        .{ "10.0.0.5", "listening on 10.0.0.5:3000" },
    };
    for (cases) |case| {
        const address = read(case[0], 3000, true).address;
        try testing.expectFmt(case[1], "{}", .{
            Listening{ .address = address, .given = case[0] != null },
        });
    }
}

test "start address: what dev says of it" {
    const only = "Only this machine reaches it. For a phone, or in a container: --address=0.0.0.0";
    const every = "Every machine of your network reaches it, at this machine's address";
    const cases = [_]struct { ?[]const u8, []const u8, []const u8 }{
        .{ null, "http://localhost:3000", only },
        .{ "::1", "http://localhost:3000", only },
        .{ "127.0.0.2", "http://127.0.0.2:3000", only },
        .{ "0.0.0.0", "http://localhost:3000", every },
        .{ "10.0.0.5", "http://10.0.0.5:3000", "Whoever reaches that address reaches it" },
        .{ "fd00::5", "http://[fd00::5]:3000", "Whoever reaches that address reaches it" },
    };
    for (cases) |case| {
        const address = read(case[0], 3000, true).address;
        try testing.expectFmt(case[1], "{}", .{DevUrl{ .address = address }});
        try testing.expectFmt(case[2], "{}", .{DevReached{ .address = address }});
    }
}

test "start address: one the machine does not have, by its name without the port" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    const first = read("fd00::5", 3000, false).address;
    try testing.expect(try listen_write(text.writer(), error.AddressNotAvailable, first));
    const second = read("203.0.113.1", 3000, false).address;
    try testing.expect(try listen_write(text.writer(), error.AddressNotAvailable, second));
    try testing.expect(std.mem.indexOf(u8, text.items, "error[address_not_here]: fd00::5 is not " ++
        "an address of this machine\n") != null);
    try testing.expect(std.mem.indexOf(u8, text.items, "error[address_not_here]: 203.0.113.1 is " ++
        "not an address of this machine\n") != null);
    text.clearRetainingCapacity();
    try testing.expect(!try listen_write(text.writer(), error.AddressInUse, first));
    try testing.expectEqual(0, text.items.len);
}
