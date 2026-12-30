//! The project's own files under `kissly dev`: read from the directory the
//! build writes them to (`annotation_files.write`), where a shipped site's
//! server holds them in its binary (`files.zig`). So a stylesheet that is
//! saved compiles nothing.
//!
//! **Only where the bytes are kept differs.** The addresses are the
//! build's, with the digest of the bytes; the build's checks and the
//! headers are the same; and a file whose bytes do not give the digits of
//! its address is not sent: such an address is answered as one that no
//! route has, as the shipped server answers it.
//!
//! In a build for `kissly dev` alone (`App.development_assets`): in a
//! shipped site's server no file is opened for a request.
//!
//! A path is taken from a request here, so it is held to the shape the
//! build gives one before anything is opened, and no link is followed on
//! the way to the file.

const std = @import("std");
const assert = std.debug.assert;
const files = @import("files.zig");

const page_size = std.heap.page_size_min;

/// What an address of the build's says: the file's name under the
/// directory, and the digest of its bytes.
const Address = struct {
    /// Before the digest, with its dot: `css/site.`.
    stem: []const u8,
    digest: []const u8,
    extension: []const u8,

    fn read(path: []const u8) ?Address {
        if (path.len > files.path_size_max) return null;
        if (!std.mem.startsWith(u8, path, files.assets_prefix)) return null;
        for (path) |char| if (!files.path_char(char)) return null;
        const relative = path[files.assets_prefix.len..];
        const dot = std.mem.lastIndexOfScalar(u8, relative, '.') orelse return null;
        const extension = relative[dot + 1 ..];
        if (files.content_type_of(extension) == null) return null;
        if (dot < files.digest_hex_size) return null;
        const stem = relative[0 .. dot - files.digest_hex_size];
        if (!std.mem.endsWith(u8, stem, ".")) return null;
        const digest = relative[stem.len..dot];
        for (digest) |char| switch (char) {
            '0'...'9', 'a'...'f' => {},
            else => return null,
        };
        // No name is empty and none begins with a dot: `..` among them,
        // and the hidden files that the build never serves.
        var names = std.mem.splitScalar(u8, stem, '/');
        while (names.next()) |name| {
            if (name.len == 0) return null;
            if (name[0] == '.') return null;
        }
        return .{ .stem = stem, .digest = digest, .extension = extension };
    }
};

pub const Mapped = struct {
    file: files.File,
    /// `file.bytes`, a mapping the caller lets go, or empty and none.
    memory: []align(page_size) const u8,

    pub fn unmap(mapped: *const Mapped) void {
        if (mapped.memory.len > 0) std.posix.munmap(mapped.memory);
    }
};

/// The file at the address `path`, whole and as its address says, from
/// `directory`; null when there is none. At most `files.file_size_max`
/// bytes are read, once a request: hashing them takes a few milliseconds.
pub fn open(directory: []const u8, path: []const u8) ?Mapped {
    assert(directory.len > 0);
    const address = Address.read(path) orelse return null;
    const memory = map(directory, &address) catch return null;
    const digest = files.digest_of(memory);
    if (!std.mem.eql(u8, &files.digest_hex(digest), address.digest)) {
        if (memory.len > 0) std.posix.munmap(memory);
        return null;
    }
    return .{
        .file = .{
            .path = path,
            .content_type = files.content_type_of(address.extension).?,
            .digest = digest,
            .bytes = memory,
        },
        .memory = memory,
    };
}

fn map(directory: []const u8, address: *const Address) ![]align(page_size) const u8 {
    var dir = try std.fs.cwd().openDir(directory, .{});
    defer dir.close();

    // One name at a time, each opened as no link: a name that is one is an
    // error, wherever it leads. Bounded by the address's length.
    var rest = address.stem;
    while (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
        const next = try dir.openDir(rest[0..slash], .{ .no_follow = true });
        dir.close();
        dir = next;
        rest = rest[slash + 1 ..];
    }
    var name_buffer: [files.path_size_max]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buffer, "{s}{s}", .{ rest, address.extension });
    // Not waited for: what is no file (a pipe) has nobody to open it.
    const flags: std.posix.O = .{ .NOFOLLOW = true, .NONBLOCK = true, .CLOEXEC = true };
    const file: std.fs.File = .{ .handle = try std.posix.openat(dir.fd, name, flags, 0) };
    defer file.close();

    const stat = try file.stat();
    if (stat.kind != .file) return error.NoFile;
    if (stat.size > files.file_size_max) return error.FileTooLarge;
    // Nothing maps no bytes.
    if (stat.size == 0) return &.{};
    // The build puts a changed file in the place of the old one and never
    // writes one over (`annotation_files.write`), so what is mapped stays.
    return try std.posix.mmap(
        null,
        @intCast(stat.size),
        std.posix.PROT.READ,
        .{ .TYPE = .SHARED },
        file.handle,
        0,
    );
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "server_dev_files: an address is the build's shape or nothing" {
    const digest = "0123456789abcdef0123456789abcdef";
    const read = Address.read("/assets/css/site." ++ digest ++ ".css").?;
    try testing.expectEqualStrings("css/site.", read.stem);
    try testing.expectEqualStrings(digest, read.digest);
    try testing.expectEqualStrings("css", read.extension);
    // The build's own writer gives what this reads.
    var buffer: [files.path_size_max]u8 = undefined;
    const written = files.asset_path(&buffer, "a/b.min.js", 7);
    try testing.expectEqualStrings("a/b.min.", Address.read(written).?.stem);
    for ([_][]const u8{
        "/assets/css/site.css",
        "/assets/site.0123456789ABCDEF0123456789abcdef.css",
        "/assets/site." ++ digest ++ ".exe",
        "/assets/site." ++ digest,
        "/assets/." ++ digest ++ ".css",
        "/assets/" ++ digest ++ ".css",
        "/assets/../secret." ++ digest ++ ".css",
        "/assets/a/../b." ++ digest ++ ".css",
        "/assets/a//b." ++ digest ++ ".css",
        "/assets//b." ++ digest ++ ".css",
        "/assets/.hidden/b." ++ digest ++ ".css",
        "/assets/a%2fb." ++ digest ++ ".css",
        "/assets/site." ++ digest ++ ".css?x=1",
        "/assets/" ++ "a" ** files.path_size_max ++ "." ++ digest ++ ".css",
        "/other/site." ++ digest ++ ".css",
    }) |path| {
        try testing.expect(Address.read(path) == null);
    }
}

test "server_dev_files: only the bytes of its address are sent, and no link is followed" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const root = try tmp.dir.realpathAlloc(arena.allocator(), ".");
    const text = "body { color: red }";
    try tmp.dir.makePath("assets/css");
    try tmp.dir.writeFile(.{ .sub_path = "outside.css", .data = text });
    try tmp.dir.writeFile(.{ .sub_path = "assets/css/site.css", .data = text });
    try tmp.dir.writeFile(.{ .sub_path = "assets/empty.txt", .data = "" });
    try tmp.dir.symLink("../outside.css", "assets/link.css", .{});
    try tmp.dir.symLink("css", "assets/linked", .{ .is_directory = true });
    try tmp.dir.makePath("assets/directory.css");
    const directory = try std.fmt.allocPrint(arena.allocator(), "{s}/assets", .{root});

    var buffer: [files.path_size_max]u8 = undefined;
    const digest = files.digest_of(text);
    const path = files.asset_path(&buffer, "css/site.css", digest);
    {
        const mapped = open(directory, path).?;
        defer mapped.unmap();

        try testing.expectEqualStrings(text, mapped.file.bytes);
        try testing.expectEqualStrings("text/css; charset=utf-8", mapped.file.content_type);
        try testing.expectEqual(digest, mapped.file.digest);
    }
    var other: [files.path_size_max]u8 = undefined;
    const empty = open(directory, files.asset_path(&other, "empty.txt", files.digest_of(""))).?;
    try testing.expectEqual(@as(usize, 0), empty.file.bytes.len);
    empty.unmap();

    // The digest of other bytes, a link to a file, one to a directory, a
    // directory, and no file: none is sent.
    try testing.expect(open(directory, files.asset_path(&other, "css/site.css", 7)) == null);
    for ([_][]const u8{ "link.css", "linked/site.css", "directory.css", "gone.css" }) |name| {
        try testing.expect(open(directory, files.asset_path(&other, name, digest)) == null);
    }
    try testing.expect(open("no-such-directory", path) == null);

    // Saved again: the old address is no file's, and the new one is.
    try tmp.dir.writeFile(.{ .sub_path = "assets/css/site.css", .data = "body {}" });
    try testing.expect(open(directory, path) == null);
    const saved = files.asset_path(&other, "css/site.css", files.digest_of("body {}"));
    const mapped = open(directory, saved).?;
    defer mapped.unmap();

    try testing.expectEqualStrings("body {}", mapped.file.bytes);
}
