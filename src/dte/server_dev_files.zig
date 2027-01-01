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
//! **Two directories.** A build puts its files in place before the server
//! runs it: the server may be compiled first, for seconds, and a build that
//! is refused is never run at all. The handlers that answer meanwhile are of
//! the build before, and name its addresses. So `dev` keeps the files of the
//! build that serves in a second directory (`served_keep`, called when one
//! does), and a file that is not in the first is looked for there.
//!
//! **The engine's file too**, as `assets/`, in a build that `dev` runs
//! (`App.build_learned`): a save of a page's own code makes another, at
//! another address, and compiles nothing. Which one the handlers' pages
//! name, and so what the server's answers are stamped with, is in a file
//! the build leaves beside it (`Build`).
//!
//! **And one list**, `places_path`: where each piece of the pages' code is
//! written, which the engine says when a piece goes wrong. It lies in the
//! copy of the handlers that runs, and not in the engine's file, for the
//! reason `write_places.zig` gives.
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

/// Where a page asks for the places, and where they are.
pub const places_address = files.engine_prefix ++ "places";
pub const places_file_name = "page_places.json";
const places_directory = "framework/run";

/// What the second directory's name has after the first's, and the second
/// of the engine's file after that one's.
const served_suffix = "-served";

/// The engine's file, in the folder `assets/` is in.
pub const engine_file_name = "client.generated.js";

/// What a build in development leaves for the server of `kissly dev`, which
/// is compiled for less than every build: put in place last, when what it
/// names is (`annotation_client.swap`).
pub const Build = struct {
    /// Of what the server is compiled from (`App.build_digest`). Another
    /// than the server's own: the build is not one this server can serve.
    server: u128,
    /// Of the whole build: what its handlers state in READY.
    handlers: u128,
    /// The engine's file, which the pages of these handlers name. Zero when
    /// no page has one.
    engine: u128,

    pub const file_name = "development_build";
    pub const text_size = 3 * (files.digest_hex_size + 1);

    pub fn text(build: *const Build) [text_size]u8 {
        var buffer: [text_size]u8 = undefined;
        const written = std.fmt.bufPrint(&buffer, "{x:0>32}\n{x:0>32}\n{x:0>32}\n", .{
            build.server, build.handlers, build.engine,
        }) catch unreachable;
        assert(written.len == text_size);
        return buffer;
    }

    /// Null for any bytes `text` does not write.
    fn parse(bytes: []const u8) ?Build {
        if (bytes.len != text_size) return null;
        var digests: [3]u128 = undefined;
        for (&digests, 0..) |*digest, index| {
            const line = bytes[index * (files.digest_hex_size + 1) ..][0..files.digest_hex_size];
            digest.* = std.fmt.parseInt(u128, line, 16) catch return null;
        }
        const build: Build = .{
            .server = digests[0],
            .handlers = digests[1],
            .engine = digests[2],
        };
        return if (std.mem.eql(u8, bytes, &build.text())) build else null;
    }

    /// The build whose `assets/` is `directory`; null when none is there.
    pub fn read(directory: []const u8) ?Build {
        var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const path = beside(&path_buffer, directory, file_name) orelse return null;
        // One byte more, so that a longer file is none.
        var buffer: [text_size + 1]u8 = undefined;
        return parse(std.fs.cwd().readFile(path, &buffer) catch return null);
    }

    /// `read`, and only a build that a server compiled from `server` can
    /// serve, its pages with the engine or without as that one's.
    pub fn read_servable(directory: []const u8, server: u128, engine: bool) ?Build {
        const build = read(directory) orelse return null;
        if (build.server != server) return null;
        if ((build.engine != 0) != engine) return null;
        return build;
    }
};

/// `name` in the folder `directory` is in.
fn beside(buffer: []u8, directory: []const u8, name: []const u8) ?[]const u8 {
    const folder = std.fs.path.dirname(directory) orelse ".";
    return std.fmt.bufPrint(buffer, "{s}/{s}", .{ folder, name }) catch null;
}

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
    if (std.mem.startsWith(u8, path, files.engine_prefix)) return engine_open(directory, path);
    const address = Address.read(path) orelse return null;
    if (open_in(directory, path, &address)) |mapped| return mapped;
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const served = std.fmt.bufPrint(&buffer, "{s}" ++ served_suffix, .{directory}) catch
        return null;
    return open_in(served, path, &address);
}

/// The engine's file at `path`, as `open` finds one of `assets/`. No part
/// of a request is in a name that is opened.
fn engine_open(directory: []const u8, path: []const u8) ?Mapped {
    inline for (.{ engine_file_name, engine_file_name ++ served_suffix }) |name| {
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const file_path = beside(&buffer, directory, name) orelse return null;
        if (engine_open_in(file_path, path)) |mapped| return mapped;
    }
    return null;
}

fn engine_open_in(file_path: []const u8, path: []const u8) ?Mapped {
    const file = std.fs.cwd().openFile(file_path, .{}) catch return null;
    const memory = map_file(file) catch return null;
    const mapped: Mapped = .{
        .file = .{
            .path = path,
            .content_type = files.engine_content_type,
            .digest = files.digest_of(memory),
            .bytes = memory,
        },
        .memory = memory,
    };
    if (std.mem.eql(u8, &files.engine_path(mapped.file.digest), path)) return mapped;
    mapped.unmap();
    return null;
}

fn open_in(directory: []const u8, path: []const u8, address: *const Address) ?Mapped {
    const memory = map(directory, address) catch return null;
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
    return map_file(file);
}

/// The list of places, or null when there is none that can be sent. Its
/// name is ours: nothing of the request is in it.
pub fn places_open() ?[]align(page_size) const u8 {
    const path = places_directory ++ "/" ++ places_file_name;
    const file = std.fs.cwd().openFile(path, .{}) catch return null;
    const memory = map_file(file) catch return null;
    return if (memory.len > 0) memory else null;
}

/// All of `file`, which is closed.
fn map_file(file: std.fs.File) ![]align(page_size) const u8 {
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

/// Make the second directory of `directory` hold the files that it holds
/// now, and no others: the build that put them there serves. And the second
/// of the engine's file, beside it, be that one (`engine_keep`). As links to
/// the same files, since the build writes none over (`annotation_files.write`).
///
/// Run by `dev`. At most `files.files_max` files, as a build has. When it
/// fails, or while it runs, what is missing is of a build that no longer
/// answers.
pub fn served_keep(gpa: std.mem.Allocator, directory: []const u8) !void {
    assert(directory.len > 0);
    try engine_keep(directory);
    const kept_path = try std.mem.concat(gpa, u8, &.{ directory, served_suffix });
    defer gpa.free(kept_path);

    const cwd = std.fs.cwd();
    try cwd.deleteTree(kept_path);
    var from = cwd.openDir(directory, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer from.close();

    var walker = try from.walk(gpa);
    defer walker.deinit();

    var kept = try cwd.makeOpenPath(kept_path, .{});
    defer kept.close();

    // A directory comes before what is in it.
    while (try walker.next()) |entry| switch (entry.kind) {
        .directory => try kept.makePath(entry.path),
        .file => std.posix.linkat(from.fd, entry.path, kept.fd, entry.path, 0) catch {
            // A file system with no links.
            try from.copyFile(entry.path, kept, entry.path, .{});
        },
        else => {},
    };
}

/// As `served_keep`, of the one file: put in place by renaming, so that
/// one is there while this runs.
fn engine_keep(directory: []const u8) !void {
    var folder = std.fs.cwd().openDir(std.fs.path.dirname(directory) orelse ".", .{}) catch |err| {
        switch (err) {
            error.FileNotFound => return,
            else => return err,
        }
    };
    defer folder.close();

    const kept = engine_file_name ++ served_suffix;
    const made = kept ++ ".next";
    try folder.deleteTree(made);
    // A file system with no links copies; no file, and there is none to keep.
    std.posix.linkat(folder.fd, engine_file_name, folder.fd, made, 0) catch {
        folder.copyFile(engine_file_name, folder, made, .{}) catch |err| switch (err) {
            error.FileNotFound => return folder.deleteTree(kept),
            else => return err,
        };
    };
    try folder.rename(made, kept);
    // Renamed over a link to the same file, both names stay.
    try folder.deleteTree(made);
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

test "server_dev_files: the files of the build that serves are sent until another serves" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(gpa, ".");
    defer gpa.free(root);

    const directory = try std.fmt.allocPrint(gpa, "{s}/assets", .{root});
    defer gpa.free(directory);

    // A project with no file has none to keep.
    try served_keep(gpa, directory);
    const names = [_][]const u8{ "css/site.css", "gone.css" };
    var buffers: [names.len + 1][files.path_size_max]u8 = undefined;
    try tmp.dir.makePath("assets/css");
    for (names) |name| try tmp.dir.writeFile(.{ .sub_path = try std.fmt.bufPrint(
        &buffers[0],
        "assets/{s}",
        .{name},
    ), .data = "old" });
    try served_keep(gpa, directory);

    // A build that does not serve yet: one file changed, one gone.
    try tmp.dir.deleteFile("assets/gone.css");
    try tmp.dir.deleteFile("assets/css/site.css");
    try tmp.dir.writeFile(.{ .sub_path = "assets/css/site.css", .data = "new" });
    const new = files.asset_path(&buffers[names.len], names[0], files.digest_of("new"));
    for (names, buffers[0..names.len]) |name, *buffer| {
        const mapped = open(directory, files.asset_path(buffer, name, files.digest_of("old"))).?;
        defer mapped.unmap();

        try testing.expectEqualStrings("old", mapped.file.bytes);
    }
    for (0..2) |_| {
        const mapped = open(directory, new).?;
        defer mapped.unmap();

        try testing.expectEqualStrings("new", mapped.file.bytes);
        // It serves: the old ones go.
        try served_keep(gpa, directory);
    }
    for (names, buffers[0..names.len]) |name, *buffer| {
        const old = files.asset_path(buffer, name, files.digest_of("old"));
        try testing.expect(open(directory, old) == null);
    }
}

test "server_dev_files: what a build leaves for the server, and nothing else, is read" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(gpa, ".");
    defer gpa.free(root);

    const directory = try std.fmt.allocPrint(gpa, "{s}/assets", .{root});
    defer gpa.free(directory);

    try testing.expectEqual(@as(?Build, null), Build.read(directory));
    const build: Build = .{ .server = 1, .handlers = std.math.maxInt(u128), .engine = 0xabc };
    const text = build.text();
    try tmp.dir.writeFile(.{ .sub_path = Build.file_name, .data = &text });
    try testing.expectEqual(@as(?Build, build), Build.read(directory));
    try testing.expectEqual(@as(?Build, build), Build.read_servable(directory, 1, true));
    // Another server's, and one whose pages have no engine.
    try testing.expectEqual(@as(?Build, null), Build.read_servable(directory, 2, true));
    try testing.expectEqual(@as(?Build, null), Build.read_servable(directory, 1, false));

    var upper = text;
    _ = std.ascii.upperString(&upper, &text);
    var signed = text;
    signed[0] = '+';
    for ([_][]const u8{ "", text[0 .. text.len - 1], &(text ++ "\n".*), &upper, &signed }) |bytes| {
        try testing.expectEqual(@as(?Build, null), Build.parse(bytes));
    }
}

test "server_dev_files: the engine's file is sent at its own address, until another serves" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(gpa, ".");
    defer gpa.free(root);

    // A project with no file in `assets/` has an engine all the same.
    const directory = try std.fmt.allocPrint(gpa, "{s}/assets", .{root});
    defer gpa.free(directory);

    const old = files.engine_path(files.digest_of("old"));
    const new = files.engine_path(files.digest_of("new"));
    try testing.expect(open(directory, &old) == null);
    try served_keep(gpa, directory);

    try tmp.dir.writeFile(.{ .sub_path = engine_file_name, .data = "old" });
    try served_keep(gpa, directory);
    // Kept twice: a save that changed nothing of it.
    try served_keep(gpa, directory);
    try testing.expect(open(directory, &new) == null);

    // A build that does not serve yet, as `annotation_files.write` puts it.
    try tmp.dir.deleteFile(engine_file_name);
    try tmp.dir.writeFile(.{ .sub_path = engine_file_name, .data = "new" });
    for ([_]struct { []const u8, []const u8 }{ .{ &old, "old" }, .{ &new, "new" } }) |case| {
        const mapped = open(directory, case[0]).?;
        defer mapped.unmap();

        try testing.expectEqualStrings(case[1], mapped.file.bytes);
        try testing.expectEqualStrings(files.engine_content_type, mapped.file.content_type);
    }
    try served_keep(gpa, directory);
    try testing.expect(open(directory, &old) == null);
    for ([_][]const u8{ "/engine-dev", "/engine-.js", "/engine-../secret.js" }) |path| {
        try testing.expect(open(directory, path) == null);
    }

    // The project's last page code is gone.
    try tmp.dir.deleteFile(engine_file_name);
    try served_keep(gpa, directory);
    try testing.expect(open(directory, &new) == null);
}
