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
    /// No `npm` on the PATH.
    npm,
    /// `npm install` ended with this code, and has said why.
    install_failed: u32,
    /// npm did what package.json says, and tsx, which loads TypeScript, or
    /// esbuild, which tsx runs on, is in no node_modules here or above.
    packages,
    /// package.json does not name the framework's package.
    package_unnamed,
};

/// How package.json names the framework's package, which `tiger-web`
/// writes there (`cli.zig`, `package_dir`).
const package_named = "\"file:tigerweb/node\"";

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

    const package = try std.fs.cwd().readFileAlloc(arena, "package.json", package_size_max);
    if (std.mem.indexOf(u8, package, package_named) == null) return .package_unnamed;
    return null;
}

const package_size_max = 1024 * 1024;

/// Whether npm has to install the project's packages: it never did, or
/// package.json or the lockfile was written since. npm writes
/// `node_modules/.package-lock.json` last, at each install.
pub fn install_needed(arena: std.mem.Allocator) !bool {
    const cwd = std.fs.cwd();
    const package = cwd.statFile("package.json") catch return false;
    const installed = cwd.statFile("node_modules/.package-lock.json") catch return true;
    if (package.mtime > installed.mtime) return true;
    if (cwd.statFile("package-lock.json")) |lock| {
        if (lock.mtime > installed.mtime) return true;
    } else |_| {}
    return try missing_of_packages(arena);
}

/// Install them, as the lockfile pins them: `npm install`, which says
/// what it does on standard error's side of this program's own output.
/// `--prefer-offline`: what npm has in its cache is not asked for again.
pub fn install(arena: std.mem.Allocator, environment: *const std.process.EnvMap) !?Missing {
    var child = std.process.Child.init(&.{
        "npm", "install", "--prefer-offline", "--no-audit", "--no-fund",
    }, arena);
    child.env_map = environment;
    const term = child.spawnAndWait() catch |err| switch (err) {
        error.FileNotFound => return .npm,
        else => return err,
    };
    const code: u32 = if (term == .Exited) term.Exited else 1;
    if (code != 0) return .{ .install_failed = code };
    if (try missing_of_packages(arena)) return .packages;
    return null;
}

fn missing_of_packages(arena: std.mem.Allocator) !bool {
    const directory = std.fs.cwd().realpathAlloc(arena, ".") catch return false;
    for ([_][]const u8{ "tsx", "esbuild", "tigerweb-node" }) |name| {
        if (package_missing(directory, name)) return true;
    }
    return false;
}

/// "v22.19.0". A text of another shape is not judged.
fn node_old(version: []const u8) bool {
    if (version.len < 2 or version[0] != 'v') return false;
    var numbers = std.mem.splitScalar(u8, version[1..], '.');
    const major = std.fmt.parseInt(u32, numbers.first(), 10) catch return false;
    return major < node_major_min;
}

/// Looked for as node does: here, then in each folder above.
pub fn package_missing(directory: []const u8, name: []const u8) bool {
    assert(std.fs.path.isAbsolute(directory));
    var current: ?[]const u8 = directory;
    while (current) |path| : (current = std.fs.path.dirname(path)) {
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const file = std.fmt.bufPrint(&buffer, "{s}/node_modules/{s}/package.json", .{
            if (path.len == 1) "" else path, name,
        }) catch continue;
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
        .npm => try writer.writeAll(
            "error: there is no `npm` here to install the project's packages with\n" ++
                "  = why: node_modules/ does not have what package.json names\n" ++
                "  = help: install npm, which comes with Node.js (https://nodejs.org)\n",
        ),
        .install_failed => |code| try writer.print(
            "error: `npm install` failed (exit {d}), for what it says above\n" ++
                "  = why: node_modules/ does not have what package.json names\n" ++
                "  = help: if the network was away, try again. Otherwise correct " ++
                "package.json\n",
            .{code},
        ),
        .packages => try writer.writeAll(
            "error: npm installed the project's packages, and tsx is not among them\n" ++
                "  = why: the handlers are TypeScript, which tsx loads\n" ++
                "  = help: npm install -D tsx\n",
        ),
        .package_unnamed => try writer.writeAll(
            "error: package.json does not name the framework's package\n" ++
                "  = why: `tiger-web` writes it to tigerweb/node, and npm takes out of " ++
                "node_modules/ what package.json does not name\n" ++
                "  = help: add the line `\"tigerweb-node\": " ++ package_named ++
                "` to \"dependencies\"\n",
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
    try std.testing.expect(package_missing("/", "tsx"));
    try tmp.dir.makePath("all/node_modules/tsx");
    try tmp.dir.writeFile(.{ .sub_path = "all/node_modules/tsx/package.json", .data = "{}" });
    try std.testing.expect(!package_missing(one, "tsx"));
    // One of the two is not enough. The repository, whose folder this
    // is in, has an esbuild of its own: a name nobody has.
    try std.testing.expect(package_missing(one, "tsx-is-not-all"));
}

test "project tools: each says what is missing, why, and what to do" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    const cases = [_]Missing{
        .node,                    .{ .node_old = "v18.20.8" }, .npm,
        .{ .install_failed = 1 }, .packages,                   .package_unnamed,
    };
    comptime assert(cases.len == std.meta.fields(Missing).len);
    for (cases) |missing| {
        text.clearRetainingCapacity();
        try write(text.writer(), missing);
        try std.testing.expect(std.mem.startsWith(u8, text.items, "error: "));
        try std.testing.expect(std.mem.indexOf(u8, text.items, "\n  = why: ") != null);
        try std.testing.expect(std.mem.indexOf(u8, text.items, "\n  = help: ") != null);
    }
}
