//! For a test that must know a server's port before the server has taken
//! it (`--port=0`, and the port the server prints, is for every other).
//!
//! A port that is picked and let go can be another process's by the time
//! the server asks for it: the server then stops with
//! `error.AddressInUse`, for a reason that is not the test's.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

/// A port nothing can take but a server started on it by number. It is
/// held by a socket that is bound and never listens. Linux gives such a
/// port to nobody who asks for any port, and lets one that names it
/// listen on it when both sockets say `SO_REUSEADDR`, as the server's
/// listener does (`io.zig`, `open_listener`). It is held across a
/// server's end too, so a second server can be started on it.
pub const PortHeld = struct {
    fd: std.posix.socket_t,
    port: u16,

    pub fn take() !PortHeld {
        assert(builtin.os.tag == .linux);

        const fd = try bind_reuse(0);
        errdefer std.posix.close(fd);

        var address = std.net.Address.initIp4(.{ 0, 0, 0, 0 }, 0);
        var address_size = address.getOsSockLen();
        try std.posix.getsockname(fd, &address.any, &address_size);
        assert(address.getPort() != 0);
        return .{ .fd = fd, .port = address.getPort() };
    }

    pub fn release(held: *PortHeld) void {
        std.posix.close(held.fd);
        held.* = undefined;
    }
};

/// Every address, as the server's: no other address of the machine is
/// left on which the port could be taken.
fn bind_reuse(port: u16) !std.posix.socket_t {
    const kind = std.posix.SOCK.STREAM | std.posix.SOCK.CLOEXEC;
    const fd = try std.posix.socket(std.posix.AF.INET, kind, 0);
    errdefer std.posix.close(fd);

    const reuse = std.mem.toBytes(@as(c_int, 1));
    try std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.REUSEADDR, &reuse);
    const address = std.net.Address.initIp4(.{ 0, 0, 0, 0 }, port);
    try std.posix.bind(fd, &address.any, address.getOsSockLen());
    return fd;
}

test "port held: only one that names it can listen on it, and again after that one" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var held = try PortHeld.take();
    defer held.release();

    for (0..2) |_| {
        const listener = try bind_reuse(held.port);
        defer std.posix.close(listener);

        try std.posix.listen(listener, 1);
        try std.testing.expectError(error.AddressInUse, bind_reuse(held.port));
    }
    // One that does not say `SO_REUSEADDR` cannot have it at all.
    const plain = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0);
    defer std.posix.close(plain);

    const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, held.port);
    try std.testing.expectError(
        error.AddressInUse,
        std.posix.bind(plain, &address.any, address.getOsSockLen()),
    );
}
