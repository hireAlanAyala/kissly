//! Packs the source a project's server is built from into one archive.
//!
//! The CLI carries the archive and unpacks it on a user's machine,
//! where the pinned compiler builds it together with the user's project
//! file (docs/internal/decision-project-compile.md). Run by the
//! build, not by hand:
//!
//!     source_archive <archive.tar.gz> <archive.id> <archive.d>
//!
//! with the repository root as working directory. The third file is a
//! dependency file: the list of files that were read, in the format
//! compilers write for `make`, from which the build learns when the
//! archive has to be made again.
//!
//! There is no list of files to keep in step with the code. What goes
//! in is what the server is made of: the roots below, every file
//! they import or embed by path, followed to the end, and the vendored
//! SQLite directory, which Zig code reaches through C and not through
//! an import. A file the server stops importing leaves the archive on
//! the next build; one it starts importing joins it. That the set is
//! enough is proved where it matters: `zig build test-project` builds a
//! server from the unpacked archive.
//!
//! The archive is the same bytes for the same source: paths sorted, one
//! fixed timestamp. Its id is the first half of its SHA-256, which the
//! CLI uses to name the directory it unpacks into, so two CLIs with
//! different source never share one. It is also the source id that a server
//! and its project's tables have to have alike (`src/dte/tables.zig`).

const std = @import("std");
const assert = std.debug.assert;

/// The build file a user's machine runs, and the root files of what it
/// builds: the server, the program `kissly check` runs, the tables that both
/// are linked with, the project the two are compiled with in place of one, and
/// the program of a project's Zig actions.
/// The `stdx` module is named in the build file, not imported by path,
/// so it is a root too.
const roots = [_][]const u8{
    "build_project.zig",
    "src/main.zig",
    "src/check_main.zig",
    "src/tables_object.zig",
    "src/project_none.zig",
    "src/dte/stdx/stdx.zig",
    // The program of a project's Zig actions (`build_actions.zig`).
    "packages/core/sidecar_core.h",
    "packages/zig/fingerprint.zig",
    "packages/zig/src/main.zig",
    "packages/zig/src/root.zig",
    "packages/zig/src/sdk.zig",
    "packages/zig/src/build_only.zig",
    "src/adapter_protocol.zig",
    "src/sidecar_core.zig",
    // The SDK of a project's Rust actions, with its source (`trees`).
    "packages/rust/sdk/Cargo.toml",
    "packages/rust/sdk/Cargo.lock",
    "packages/rust/sdk/build.rs",
};

/// Reached through `@cImport` and `addCSourceFile`, which name no
/// path this tool can follow.
const directories = [_][]const u8{
    "src/vendor/sqlite3",
};

/// Folders taken whole, with the folders in them: the Rust SDK's source,
/// which the Rust compiler reads and this tool does not follow.
const trees = [_][]const u8{
    "packages/rust/sdk/src",
};

const file_size_max = 16 * 1024 * 1024;
/// More files than the whole repository has: the bound on the walk.
const files_max = 4096;
/// tar stores whole seconds and treats 0 as "now".
const timestamp_fixed = 1;

/// Hex digits: what `-Dframework-source-id` takes (`build_project.zig`).
pub const id_length = 32;

pub fn main() !void {
    var arena_instance = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();

    const args = try std.process.argsAlloc(arena);
    if (args.len != 4) {
        std.log.err("usage: source_archive <archive.tar.gz> <archive.id> <archive.d>", .{});
        std.process.exit(1);
    }

    const paths = try source_paths(arena, std.fs.cwd());
    const archive = try archive_build(arena, std.fs.cwd(), paths);

    try std.fs.cwd().writeFile(.{ .sub_path = args[1], .data = archive });
    try std.fs.cwd().writeFile(.{ .sub_path = args[2], .data = &archive_id(archive) });
    try std.fs.cwd().writeFile(.{
        .sub_path = args[3],
        .data = try dependency_file(arena, std.fs.cwd(), args[1], paths),
    });
}

/// `<archive>: <file> <file> ...` with absolute paths, since the build
/// reads it from another working directory. A path with a space in it
/// would need escaping; the repository has none and one is refused.
fn dependency_file(
    arena: std.mem.Allocator,
    root: std.fs.Dir,
    archive_path: []const u8,
    paths: []const []const u8,
) ![]const u8 {
    const root_path = try root.realpathAlloc(arena, ".");
    var text = std.ArrayList(u8).init(arena);
    try text.writer().print("{s}:", .{archive_path});
    for (paths) |path| {
        if (std.mem.indexOfScalar(u8, path, ' ') != null) return error.PathHasSpace;
        try text.writer().print(" \\\n  {s}/{s}", .{ root_path, path });
    }
    try text.append('\n');
    return text.items;
}

pub fn archive_id(archive: []const u8) [id_length]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(archive, &digest, .{});
    return std.fmt.bytesToHex(digest[0 .. id_length / 2].*, .lower);
}

/// Every file the server's source consists of, sorted.
fn source_paths(arena: std.mem.Allocator, root: std.fs.Dir) ![]const []const u8 {
    var seen = std.StringArrayHashMap(void).init(arena);
    for (roots) |path| try seen.put(path, {});

    // The map is the work list: entries are appended while it is walked.
    var index: usize = 0;
    while (index < seen.count()) : (index += 1) {
        if (seen.count() > files_max) return error.TooManyFiles;
        const path = seen.keys()[index];
        if (!std.mem.endsWith(u8, path, ".zig")) continue;

        const source = try root.readFileAllocOptions(arena, path, file_size_max, null, 1, 0);
        const references = try references_by_path(arena, path, source);
        for (references) |reference| try seen.put(reference, {});
    }

    for (trees) |tree_path| {
        var tree = try root.openDir(tree_path, .{ .iterate = true });
        defer tree.close();

        var walker = try tree.walk(arena);
        while (try walker.next()) |entry| {
            if (entry.kind == .directory) continue;
            if (entry.kind != .file) return error.UnexpectedEntryInDirectory;
            try seen.put(try std.fs.path.join(arena, &.{ tree_path, entry.path }), {});
        }
    }

    for (directories) |directory_path| {
        var directory = try root.openDir(directory_path, .{ .iterate = true });
        defer directory.close();

        var entries = directory.iterate();
        while (try entries.next()) |entry| {
            if (entry.kind != .file) return error.UnexpectedEntryInDirectory;
            const path = try std.fs.path.join(arena, &.{ directory_path, entry.name });
            try seen.put(path, {});
        }
    }

    const paths = try arena.dupe([]const u8, seen.keys());
    std.mem.sort([]const u8, paths, {}, struct {
        fn less_than(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less_than);
    return paths;
}

/// The files a Zig source names by path: an import of a `.zig` file or
/// an embedded file, resolved against the directory of the file that
/// names it. Imports by module name (`std`, `stdx`, `project`) name no
/// file. Read from the token stream, so a comment or a string that
/// merely looks like an import is not one.
fn references_by_path(
    arena: std.mem.Allocator,
    path: []const u8,
    source: [:0]const u8,
) ![]const []const u8 {
    var references = std.ArrayList([]const u8).init(arena);
    const directory = std.fs.path.dirname(path) orelse "";

    var tokenizer = std.zig.Tokenizer.init(source);
    while (true) {
        const builtin = tokenizer.next();
        if (builtin.tag == .eof) break;
        if (builtin.tag != .builtin) continue;

        const name = source[builtin.loc.start..builtin.loc.end];
        const is_import = std.mem.eql(u8, name, "@import");
        const is_embed = std.mem.eql(u8, name, "@embedFile");
        if (!is_import and !is_embed) continue;

        if (tokenizer.next().tag != .l_paren) return error.ImportWithoutParenthesis;
        const argument = tokenizer.next();
        if (argument.tag != .string_literal) {
            // An embedded file whose name is computed cannot be
            // followed, and would be missing on a user's machine.
            diagnose("{s}: {s} of a name that is not a string literal", .{ path, name });
            return error.ReferenceNotLiteral;
        }
        const literal = source[argument.loc.start..argument.loc.end];
        const referenced = try std.zig.string_literal.parseAlloc(arena, literal);
        if (is_import and !std.mem.endsWith(u8, referenced, ".zig")) continue;

        const resolved = try std.fs.path.resolvePosix(arena, &.{ directory, referenced });
        if (std.mem.startsWith(u8, resolved, "..")) {
            diagnose("{s}: {s} leaves the repository", .{ path, referenced });
            return error.ReferenceOutsideRepository;
        }
        try references.append(resolved);
    }
    return references.items;
}

/// Says which file and why, next to the error that is returned. Silent
/// in tests, where a logged error fails the test that expects it.
fn diagnose(comptime format: []const u8, arguments: anytype) void {
    if (!@import("builtin").is_test) std.log.err(format, arguments);
}

fn archive_build(
    arena: std.mem.Allocator,
    root: std.fs.Dir,
    paths: []const []const u8,
) ![]const u8 {
    assert(paths.len >= roots.len);

    var tar_bytes = std.ArrayList(u8).init(arena);
    var tar = std.tar.writer(tar_bytes.writer());
    for (paths) |path| {
        const content = try root.readFileAlloc(arena, path, file_size_max);
        try tar.writeFileBytes(path, content, .{ .mode = 0o644, .mtime = timestamp_fixed });
    }
    try tar.finish();

    var archive = std.ArrayList(u8).init(arena);
    var tar_stream = std.io.fixedBufferStream(tar_bytes.items);
    try std.compress.gzip.compress(tar_stream.reader(), archive.writer(), .{});
    assert(archive.items.len > 0);
    return archive.items;
}

test "references_by_path: imports and embeds by path, not by module name" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();

    // `$` stands for `@` here and is replaced below: tidy reads this
    // file's text for imports too, and would take the fixture's for
    // real ones.
    const template =
        \\const std = $import("std");
        \\const stdx = $import("stdx");
        \\const http = $import("dte/http.zig");
        \\const up = $import("../build_project.zig");
        \\const page = $embedFile("pages/index.html");
        \\// const never = $import("comment.zig");
        \\const text = "$import(\"string.zig\")";
    ;
    const source = try arena.dupeZ(u8, template);
    std.mem.replaceScalar(u8, source, '$', '@');

    const references = try references_by_path(arena, "src/main.zig", source);
    try std.testing.expectEqual(@as(usize, 3), references.len);
    try std.testing.expectEqualStrings("src/dte/http.zig", references[0]);
    try std.testing.expectEqualStrings("build_project.zig", references[1]);
    try std.testing.expectEqualStrings("src/pages/index.html", references[2]);
}

test "references_by_path: a reference that leaves the repository is an error" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const source = try arena.dupeZ(u8, "const out = $import(\"../../elsewhere.zig\");");
    std.mem.replaceScalar(u8, source, '$', '@');
    try std.testing.expectError(
        error.ReferenceOutsideRepository,
        references_by_path(arena, "src/main.zig", source),
    );
}

test "archive: the server's source, the same bytes each time" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();

    // Tests run with the repository root as working directory.
    const paths = try source_paths(arena, std.fs.cwd());
    const holds = struct {
        fn holds(haystack: []const []const u8, needle: []const u8) bool {
            for (haystack) |path| if (std.mem.eql(u8, path, needle)) return true;
            return false;
        }
    }.holds;
    try std.testing.expect(holds(paths, "build_project.zig"));
    try std.testing.expect(holds(paths, "src/main.zig"));
    try std.testing.expect(holds(paths, "src/check_main.zig"));
    try std.testing.expect(holds(paths, "src/tables_object.zig"));
    try std.testing.expect(holds(paths, "src/project_none.zig"));
    try std.testing.expect(holds(paths, "src/dte/server.zig"));
    try std.testing.expect(holds(paths, "src/dte/stdx/stdx.zig"));
    try std.testing.expect(holds(paths, "src/vendor/sqlite3/sqlite3.c"));
    // No project's files: a server is built from the framework and the
    // user's project, never from the shop.
    for (paths) |path| {
        try std.testing.expect(!std.mem.startsWith(u8, path, "examples/"));
        try std.testing.expect(!std.mem.endsWith(u8, path, "/project.generated.zig"));
    }

    const first = try archive_build(arena, std.fs.cwd(), paths);
    const second = try archive_build(arena, std.fs.cwd(), paths);
    try std.testing.expectEqualSlices(u8, first, second);
    try std.testing.expectEqualStrings(&archive_id(first), &archive_id(second));
}
