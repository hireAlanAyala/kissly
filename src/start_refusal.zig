//! Why a start is refused for the folder it is run in, or for its port,
//! in words for the person at the terminal. Each is an ordinary mistake
//! of a first start. What refuses the database's folder and files is in
//! `data_folder.zig`.

const std = @import("std");
const project_root = @import("project_root.zig");
const project_tools = @import("project_tools.zig");
const script = @import("framework/server_processes.zig").sidecar_script_typescript;

/// Why the project's handlers can never run from the working directory.
/// False: nothing is known against it, and nothing was written. Without
/// this each process of them ended with Node's own error, was started
/// again, and said it again, while every page failed.
pub fn handlers_write(writer: anytype) !bool {
    const cwd = std.fs.cwd();
    var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder = std.posix.getcwd(&folder_buffer) catch "a folder that was deleted";
    if (cwd.access(project_root.settings_name, .{})) |_| {} else |_| {
        try writer.print("error: the server was started in {s}, which is not in a project\n" ++
            "  = why: it runs the project's handlers from the project's folder: no page could " ++
            "be answered\n" ++
            "  = help: `cd` to the project's folder first, the one with .tigerweb in it " ++
            "(systemd: WorkingDirectory=). Nothing was changed\n", .{folder});
        return true;
    }
    if (cwd.access(script, .{})) |_| {} else |_| {
        try writer.print("error: the framework's package is not in {s}\n" ++
            "  = why: the server runs the project's handlers with " ++ script ++ ", and it is " ++
            "not there: no page could be answered\n" ++
            "  = help: build the project there with `tiger-web build`, which writes it. A copy " ++
            "of a built project needs all of its tigerweb/. Nothing was changed\n", .{folder});
        return true;
    }
    if (project_tools.package_missing(folder, "tsx")) {
        try writer.print("error: the project's packages are not in {s}\n" ++
            "  = why: the handlers are TypeScript, which the package tsx loads, and it is in " ++
            "no node_modules there: no page could be answered\n" ++
            "  = help: `npm ci`, in the project's folder. A copy of a built project needs its " ++
            "node_modules too. Nothing was changed\n", .{folder});
        return true;
    }
    return false;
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
