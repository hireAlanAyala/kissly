//! `zig build compiler-app`: the application that keeps the record of
//! builds (`packages/compiler/`), built by the `kissly` of this source, as
//! anyone builds a project of their own: its folder is copied, and
//! `kissly build` run there.
//!
//! It is built into `<cache>/compiler-<id>/`, and is there whole or not at
//! all: the folder has another name until the build in it has ended well.
//! `<id>` says what it was made of (`id_of`), so the same is built once,
//! and a change to Kissly or to the application gets a folder of its own.

const std = @import("std");
const assert = std.debug.assert;

const place = @import("compile_record_place.zig");
const toolchain = @import("toolchain.zig");

const folder_source = "packages/compiler";

/// The program that serves it, in the folder that is made.
pub const server_path = "framework/bin/server";

/// What a build or a check of the application leaves beside it
/// (`packages/compiler/.gitignore`), which is no source of it.
const folder_made = "framework";

/// And the data of a run, and of what SQLite and the server keep beside it
/// (`site.db-wal`, `site.db.failures`).
const data_prefix = "site.db";

/// Files of the application: some forty in January 2027.
const files_max = 1024;

/// Of one of them. A test holds a text in pieces, some tens of kilobytes.
const file_bytes_max = 4 * 1024 * 1024;

/// The bytes of `kissly`, which carries SQLite's source: some tens of
/// megabytes, and more when it is built to be debugged.
const program_bytes_max = 1024 * 1024 * 1024;

pub const Options = struct {
    /// The program that builds it, absolute.
    cli: []const u8,
    /// The compiler, absolute.
    zig: []const u8,
    /// Where it goes, and what `kissly build` keeps. Absolute.
    cache: []const u8,
};

pub const Made = struct {
    /// Absolute.
    path: []const u8,
    /// False: it was there.
    built: bool,
};

pub const File = struct { path: []const u8, bytes: []const u8 };

/// Build it unless it is there. `root` is the repository's.
pub fn make(arena: std.mem.Allocator, root: std.fs.Dir, options: *const Options) !Made {
    assert(std.fs.path.isAbsolute(options.cli));
    assert(std.fs.path.isAbsolute(options.zig));
    assert(std.fs.path.isAbsolute(options.cache));
    const files = try files_read(arena, root);
    const id = id: {
        const program = try std.fs.cwd().readFileAlloc(arena, options.cli, program_bytes_max);
        break :id id_of(program, files);
    };
    const name = try std.fmt.allocPrint(arena, place.app_prefix ++ "{s}", .{&id});
    const path = try std.fs.path.join(arena, &.{ options.cache, name });
    try std.fs.cwd().makePath(options.cache);
    var cache = try std.fs.cwd().openDir(options.cache, .{});
    defer cache.close();

    if (try folder_there(cache, name)) return .{ .path = path, .built = false };

    // As the folders of `toolchain.zig` are called until they are whole. Two
    // that build at once each have their own.
    const partial = try std.fmt.allocPrint(arena, "{s}.partial-{x:0>16}", .{
        name, std.crypto.random.int(u64),
    });
    errdefer cache.deleteTree(partial) catch {};

    try files_write(cache, partial, files);
    const folder = try std.fs.path.join(arena, &.{ options.cache, partial });
    try build(arena, folder, options);
    cache.rename(partial, name) catch |err| switch (err) {
        // Another was done first, with the same id: the two are of the same
        // program and the same files.
        error.PathAlreadyExists => try cache.deleteTree(partial),
        else => return err,
    };
    return .{ .path = path, .built = true };
}

fn folder_there(cache: std.fs.Dir, name: []const u8) !bool {
    var folder = cache.openDir(name, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer folder.close();
    // It was renamed only once the build had ended well.
    folder.access(server_path, .{}) catch return error.CompilerFolderNotWhole;
    return true;
}

/// The application's own files, in the order of their paths.
fn files_read(arena: std.mem.Allocator, root: std.fs.Dir) ![]const File {
    var source = try root.openDir(folder_source, .{ .iterate = true });
    defer source.close();

    var files = std.ArrayList(File).init(arena);
    var walker = try source.walk(arena);
    defer walker.deinit();

    while (try walker.next()) |entry| {
        if (!is_source(entry.path)) continue;
        if (entry.kind != .file) continue;
        if (files.items.len == files_max) return error.TooManyFiles;
        try files.append(.{
            .path = try arena.dupe(u8, entry.path),
            .bytes = try source.readFileAlloc(arena, entry.path, file_bytes_max),
        });
    }
    std.mem.sort(File, files.items, {}, struct {
        fn less(_: void, a: File, b: File) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.less);
    assert(files.items.len > 0);
    return files.items;
}

/// Whether `path`, from the application's folder, is the application's.
fn is_source(path: []const u8) bool {
    assert(path.len > 0);
    const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
    if (std.mem.eql(u8, path[0..end], folder_made)) return false;
    return !std.mem.startsWith(u8, path, data_prefix);
}

/// What it is made of: `kissly`, which holds the scanner, the source of the
/// server and the SDK, and every file of the application, its settings too.
/// The id of the source `kissly` carries is not enough: it names neither
/// the scanner nor the application.
pub fn id_of(program: []const u8, files: []const File) [32]u8 {
    assert(program.len > 0);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    part_hash(&hasher, program);
    for (files, 0..) |file, index| {
        // One order, so that one set of files has one id.
        if (index > 0) assert(std.mem.lessThan(u8, files[index - 1].path, file.path));
        part_hash(&hasher, file.path);
        part_hash(&hasher, file.bytes);
    }
    const digest = hasher.finalResult();
    return std.fmt.bytesToHex(digest[0..16].*, .lower);
}

/// Its length before it: no two lists of parts are the same bytes.
fn part_hash(hasher: *std.crypto.hash.sha2.Sha256, part: []const u8) void {
    var size: [8]u8 = undefined;
    std.mem.writeInt(u64, &size, part.len, .little);
    hasher.update(&size);
    hasher.update(part);
}

fn files_write(cache: std.fs.Dir, name: []const u8, files: []const File) !void {
    var folder = try cache.makeOpenPath(name, .{});
    defer folder.close();

    for (files) |file| {
        if (std.fs.path.dirname(file.path)) |parent| try folder.makePath(parent);
        try folder.writeFile(.{ .sub_path = file.path, .data = file.bytes });
    }
}

/// `kissly build`, whose words, errors included, are this program's.
fn build(arena: std.mem.Allocator, folder: []const u8, options: *const Options) !void {
    var env = try std.process.getEnvMap(arena);
    try env.put("KISSLY_ZIG", options.zig);
    try env.put("KISSLY_CACHE", options.cache);
    var child = std.process.Child.init(&.{ options.cli, "build" }, arena);
    child.cwd = folder;
    child.env_map = &env;
    child.stdin_behavior = .Ignore;
    // Stdout is for the folder's path alone (`main`).
    child.stdout_behavior = .Ignore;
    const term = try child.spawnAndWait();
    if (term != .Exited or term.Exited != 0) return error.CompilerNotBuilt;
}

/// `compiler_app <kissly> <zig> <cache when KISSLY_CACHE is not set>
/// [--record]`, run in the repository's root. It says where the application is.
///
/// With `--record` it goes into the cache that `kissly` itself uses, and from
/// then on keeps the record of every project built with that cache by a
/// `kissly` of this source (`compile_place.zig`).
pub fn main() !u8 {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const args = try std.process.argsAlloc(arena);
    assert(args.len >= 4); // build.zig gives them.
    const recording = args.len == 5 and std.mem.eql(u8, args[4], "--record");
    if (args.len > 4 and !recording) {
        std.debug.print("error[argument_unknown]: `{s}` is not an argument of compiler-app\n" ++
            "  = help: the one it takes is --record\n", .{args[args.len - 1]});
        return 1;
    }
    const made = try make(arena, std.fs.cwd(), &.{
        .cli = args[1],
        .zig = args[2],
        .cache = if (recording)
            (try toolchain.cache_open(arena)).path
        else
            std.posix.getenv("KISSLY_CACHE") orelse args[3],
    });
    if (recording) {
        var cache = try toolchain.cache_open(arena);
        defer cache.dir.close();

        const name = std.fs.path.basename(made.path);
        try place.pointer_write(cache.dir, name[place.app_prefix.len..][0..32].*);
    }
    try std.io.getStdOut().writer().print("{s}{s}\n", .{
        made.path, if (made.built) "" else " (there already)",
    });
    return 0;
}

test "compiler app: its id is of every part, and of nothing else" {
    const files = [_]File{
        .{ .path = "a", .bytes = "one" },
        .{ .path = "b", .bytes = "two" },
    };
    const id = id_of("program", &files);
    try std.testing.expectEqualStrings(&id, &id_of("program", &files));
    for ([_]struct { []const u8, [2]File }{
        .{ "programs", files },
        .{ "program", .{ .{ .path = "a", .bytes = "onE" }, files[1] } },
        .{ "program", .{ files[0], .{ .path = "c", .bytes = "two" } } },
        // The same bytes one after the other, cut at another place.
        .{ "program", .{ .{ .path = "ao", .bytes = "ne" }, files[1] } },
    }) |case| {
        const program, const other = case;
        try std.testing.expect(!std.mem.eql(u8, &id, &id_of(program, &other)));
    }
    try std.testing.expect(!std.mem.eql(u8, &id, &id_of("program", files[0..1])));
}

test "compiler app: what a run leaves in its folder is not its source" {
    for ([_][]const u8{
        "framework",   "framework/bin/server", "site.db",
        "site.db-wal", "site.db.failures",
    }) |path| try std.testing.expect(!is_source(path));
    for ([_][]const u8{
        "src/save_file.zig", "schema.sql",    "audit.txt",  "framework.txt",
        "src/framework",     "tests/site.db", ".gitignore", ".framework",
    }) |path| try std.testing.expect(is_source(path));
}
