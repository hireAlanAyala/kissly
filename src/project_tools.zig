//! Whether this machine and this folder have what runs a TypeScript
//! project's handlers, asked before anything is built: node, new enough,
//! and the project's packages. Without the check a missing one shows as a
//! stack of node's own files, or as a syntax error in the SDK.

const std = @import("std");
const assert = std.debug.assert;

/// The oldest node the SDK runs on: `engines` in packages/ts/package.json,
/// held to it where that file is carried (`cli.zig`, `package_files`).
pub const node_major_min = 22;

pub const Missing = union(enum) {
    /// No `node` on the PATH.
    node,
    /// `node --version`, older than `node_major_min`.
    node_old: []const u8,
    /// `npm install` was not run: tsx, which loads TypeScript, is not in
    /// this folder's node_modules or in one above it; or it was cut
    /// short: esbuild, which tsx runs on, is not.
    packages,
};

/// What is missing for the project of the current directory; null when
/// nothing is, or when it is no node project (another language's). What
/// cannot be told is let through: what runs next says it.
pub fn check(arena: std.mem.Allocator) !?Missing {
    std.fs.cwd().access("package.json", .{}) catch return null;
    const result = std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{ "node", "--version" },
        .max_output_bytes = 4096,
    }) catch |err| switch (err) {
        error.FileNotFound => return .node,
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const version = std.mem.trim(u8, result.stdout, " \n");
    if (node_old(version)) return .{ .node_old = version };

    const directory = std.fs.cwd().realpathAlloc(arena, ".") catch return null;
    for ([_][]const u8{ "tsx", "esbuild" }) |name| {
        if (try package_missing(arena, directory, name)) return .packages;
    }
    return null;
}

/// "v22.19.0". A text of another shape is not judged.
fn node_old(version: []const u8) bool {
    if (version.len < 2 or version[0] != 'v') return false;
    var numbers = std.mem.splitScalar(u8, version[1..], '.');
    const major = std.fmt.parseInt(u32, numbers.first(), 10) catch return false;
    return major < node_major_min;
}

/// Looked for as node does: here, then in each folder above.
fn package_missing(arena: std.mem.Allocator, directory: []const u8, name: []const u8) !bool {
    assert(std.fs.path.isAbsolute(directory));
    var current: ?[]const u8 = directory;
    while (current) |path| : (current = std.fs.path.dirname(path)) {
        const file = try std.fs.path.join(arena, &.{ path, "node_modules", name, "package.json" });
        std.fs.cwd().access(file, .{}) catch continue;
        return false;
    }
    return true;
}

pub fn write(writer: anytype, missing: Missing) !void {
    switch (missing) {
        .node => try writer.print(
            "error: there is no `node` here to run the handlers with\n" ++
                "  = why: a TypeScript project's handlers run in Node.js\n" ++
                "  = help: install Node.js {d} or later (https://nodejs.org), or open the " ++
                "terminal where it is installed\n",
            .{node_major_min},
        ),
        .node_old => |version| try writer.print(
            "error: node {s} is too old\n" ++
                "  = why: the handlers run in Node.js, of version {d} or later\n" ++
                "  = help: install a newer one (https://nodejs.org), or switch to it: " ++
                "`node --version` says which one this terminal has\n",
            .{ version, node_major_min },
        ),
        .packages => try writer.writeAll(
            "error: the project's packages are not installed\n" ++
                "  = why: package.json names them, and node_modules/ does not have them\n" ++
                "  = help: npm install\n",
        ),
    }
}

test "project tools: the versions of node that are refused" {
    for ([_][]const u8{ "v18.20.8", "v21.9.0", "v8.0.0" }) |version| {
        try std.testing.expect(node_old(version));
    }
    // The last three are not judged.
    for ([_][]const u8{ "v22.0.0", "v23.1.0", "v100.0.0", "", "v", "built" }) |version| {
        try std.testing.expect(!node_old(version));
    }
}

test "project tools: packages are looked for here and in the folders above" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("all/one");
    const one = try tmp.dir.realpathAlloc(arena, "all/one");
    // No folder is above this one.
    try std.testing.expect(try package_missing(arena, "/", "tsx"));
    try tmp.dir.makePath("all/node_modules/tsx");
    try tmp.dir.writeFile(.{ .sub_path = "all/node_modules/tsx/package.json", .data = "{}" });
    try std.testing.expect(!try package_missing(arena, one, "tsx"));
    // One of the two is not enough. The repository, whose folder this
    // is in, has an esbuild of its own: a name nobody has.
    try std.testing.expect(try package_missing(arena, one, "tsx-is-not-all"));
}

test "project tools: each says what is missing, why, and what to do" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    const cases = [_]Missing{ .node, .{ .node_old = "v18.20.8" }, .packages };
    comptime assert(cases.len == std.meta.fields(Missing).len);
    for (cases) |missing| {
        text.clearRetainingCapacity();
        try write(text.writer(), missing);
        try std.testing.expect(std.mem.startsWith(u8, text.items, "error: "));
        try std.testing.expect(std.mem.indexOf(u8, text.items, "\n  = why: ") != null);
        try std.testing.expect(std.mem.indexOf(u8, text.items, "\n  = help: ") != null);
    }
}
