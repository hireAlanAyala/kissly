//! Why a start cannot listen on its port, in words for the person at the
//! terminal. A taken port is an ordinary mistake of a first start, and
//! the system's own name for it (`AddressInUse`) says neither what is
//! wrong nor what to do. What refuses the database's folder and files is
//! in `data_folder.zig`.

const std = @import("std");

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
