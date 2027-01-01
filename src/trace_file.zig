//! The file a running server writes a trace to: made in its working
//! directory, and why it could not be, in words for the person who asked
//! for the trace. They may be another user in another folder, so the
//! words name the server's folder and its user. The error the standard
//! library gives is not enough: a disk that is mounted read-only
//! (EROFS), as a service's often is, is `Unexpected` there.

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;
const posix = std.posix;

pub const Made = union(enum) {
    file: std.fs.File,
    refused: posix.E,
};

/// A new file in the working directory, never one that is there.
pub fn make(name: [:0]const u8) Made {
    assert(name.len > 0);
    assert(std.mem.indexOfScalar(u8, name, '/') == null);
    while (true) {
        const flags: posix.O = .{
            .ACCMODE = .WRONLY,
            .CREAT = true,
            .EXCL = true,
            .CLOEXEC = true,
        };
        // Written by the server alone, whatever its umask, and read by whoever asked for the
        // trace, who may be another user. As the files of TigerBeetle since their d65daf486.
        const result = std.c.open(name, flags, @as(posix.mode_t, 0o644));
        switch (posix.errno(result)) {
            .SUCCESS => return .{ .file = .{ .handle = result } },
            .INTR => continue,
            else => |errno| return .{ .refused = errno },
        }
    }
}

/// The longest folder that is named. The words are one answer on the
/// admin socket (`admin.answer_size_max`, 2 KiB), and name it twice.
pub const folder_size_max = 512;

/// Why there is no trace. `folder` is the server's working directory;
/// null when it has no name any more, or one too long to say.
pub fn refusal_write(
    writer: anytype,
    errno: posix.E,
    folder: ?[]const u8,
    user: posix.uid_t,
) !void {
    if (folder) |path| assert(path.len <= folder_size_max);
    const named = folder orelse "the server's working directory";
    const cause: Cause = .{ .errno = errno };
    const title = "the server could not make the trace's file in {s}\n" ++
        "  = cause: {}\n" ++
        "  = why: the server writes it in the folder it was started in, ";
    try switch (errno) {
        .ACCES, .PERM => command_error.write(writer, .trace_unmade, title ++
            "and its user, {d}, may not write there\n" ++
            "  = help: let that user write there for the time of the trace, as with `sudo chown " ++
            "{d} {s}`. The server needs no new start\n", .{ named, cause, user, user, named }),
        .ROFS => command_error.write(writer, .trace_unmade, title ++ "and that folder can only " ++
            "be read by it\n" ++
            "  = help: let the server write there, and start it again. The disk may be mounted " ++
            "read-only (`findmnt -T {s}`), or, under systemd, the service's file may say so " ++
            "(ReadWritePaths= lets it write in a folder)\n", .{ named, cause, named }),
        .NOSPC, .DQUOT => command_error.write(writer, .trace_unmade, title ++
            "and the disk has no room there\n" ++
            "  = help: make room (`df -h {s}`), and ask again\n", .{ named, cause, named }),
        .EXIST => command_error.write(writer, .trace_unmade, title ++ "named for the second it " ++
            "begins, and another trace began in this one\n" ++
            "  = help: ask again\n", .{ named, cause }),
        .NOENT => command_error.write(writer, .trace_unmade, title ++ "and that folder has been " ++
            "deleted since\n" ++
            "  = help: start the server again, in the project's folder\n", .{ named, cause }),
        else => command_error.write(writer, .trace_unmade, title ++ "and the system refused it\n" ++
            "  = help: start the server in a folder where its user can make a file\n", .{
            named, cause,
        }),
    };
}

/// The system's words, with the error's name.
const Cause = struct {
    errno: posix.E,

    pub fn format(cause: Cause, comptime _: []const u8, _: anytype, w: anytype) !void {
        try w.print("{s} (E{s})", .{
            strerror(@intFromEnum(cause.errno)),
            std.enums.tagName(posix.E, cause.errno) orelse "?",
        });
    }
};

/// strerror(3), which the standard library does not declare.
extern "c" fn strerror(errno: c_int) [*:0]const u8;
/// geteuid(2): the user whose rights a file is made with.
pub extern "c" fn geteuid() posix.uid_t;

test "trace file: no other user may write it, even where the umask lets them" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var cwd = try std.fs.cwd().openDir(".", .{});
    defer cwd.close();

    try tmp.dir.setAsCwd();
    defer cwd.setAsCwd() catch unreachable;

    const umask_before = std.c.umask(0);
    defer _ = std.c.umask(umask_before);

    const made = make("trace.json");
    try std.testing.expect(made == .file);
    defer made.file.close();

    try std.testing.expectEqual(@as(posix.mode_t, 0o644), try made.file.mode() & 0o777);
}

test "trace file: why there is none, and the longest of it is one answer" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    try refusal_write(text.writer(), .ACCES, "/srv/shop", 998);
    try std.testing.expectEqualStrings(
        "error[trace_unmade]: the server could not make the trace's file in /srv/shop\n" ++
            "  = cause: Permission denied (EACCES)\n" ++
            "  = why: the server writes it in the folder it was started in, and its user, 998, " ++
            "may not write there\n" ++
            "  = help: let that user write there for the time of the trace, as with " ++
            "`sudo chown 998 /srv/shop`. The server needs no new start\n",
        text.items,
    );
    const longest = "/" ** folder_size_max;
    for (std.enums.values(posix.E)) |errno| {
        if (errno == .SUCCESS) continue;
        text.clearRetainingCapacity();
        try refusal_write(text.writer(), errno, longest, std.math.maxInt(posix.uid_t));
        try std.testing.expect(text.items.len < @import("dte/admin.zig").answer_size_max);
        try std.testing.expect(std.mem.indexOf(u8, text.items, "\n  = help: ") != null);
    }
}
