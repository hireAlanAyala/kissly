//! The fingerprint of a project's Zig actions: a hash of the code their
//! program is compiled from, which it says in its READY. The server keeps
//! it beside each recorded CALL, and `kissly replay` compares it: another
//! answer from the same code comes from something the action was not
//! given. `packages/ts/src/fingerprint.ts` is the TypeScript adapter's;
//! this one is taken when the program is compiled, since a compiled
//! program no longer has the files.
//!
//! What is hashed: the project file and the table of actions the scanner
//! wrote, every file of the folder of actions (an action imports its
//! neighbours by path, and nothing outside that folder), and every file of
//! the adapter's own source.
//!
//! Not seen: the compiler, and what the adapter takes of the server's
//! source (`src/adapter_protocol.zig`), which READY's build digest and
//! protocol version stand for.
//!
//! The hash is SHA-256 of a first line, the number of files as a u32, and
//! each file in the order of its name: the name's length as a u32, the
//! name, the content's length as a u64, the content; the numbers are
//! little-endian. So no two sets of files give the hash the same bytes. A
//! name is a word for where the file comes from and its path in that
//! place, never a path of this machine. The fingerprint is the first 16
//! bytes read big-endian; 0 means "unknown" on the wire, so a hash of 0
//! is taken as 1.

const std = @import("std");
const assert = std.debug.assert;

const Sha256 = std.crypto.hash.sha2.Sha256;

const first_line = "kissly zig actions fingerprint 1\n";

/// The most files hashed, and the most bytes in all: the TypeScript
/// adapter's limits (`fingerprint_files_max`, `fingerprint_bytes_max`),
/// each many times what an app has. Past one the build fails and says so.
const files_max = 4096;
const bytes_max = 64 * 1024 * 1024;

const File = struct {
    name: []const u8,
    content: []const u8,

    fn before(_: void, a: File, b: File) bool {
        return std.mem.lessThan(u8, a.name, b.name);
    }
};

/// The files of one program, as they are found.
const Files = struct {
    arena: std.mem.Allocator,
    found: std.ArrayListUnmanaged(File) = .empty,
    bytes: usize = 0,

    fn file_add(files: *Files, name: []const u8, dir: std.fs.Dir, path: []const u8) !void {
        if (files.found.items.len == files_max) return error.FilesTooMany;
        const content = dir.readFileAlloc(files.arena, path, bytes_max - files.bytes) catch |err|
            switch (err) {
                error.FileTooBig => return error.BytesTooMany,
                else => return err,
            };
        files.bytes += content.len;
        assert(files.bytes <= bytes_max);
        try files.found.append(files.arena, .{ .name = name, .content = content });
    }

    /// Every file under `path`, each named `<place>/<its path there>`.
    fn folder_add(files: *Files, place: []const u8, path: []const u8) !void {
        var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
        defer dir.close();

        var walker = try dir.walk(files.arena);
        // Each turn takes one entry; `file_add` bounds the files.
        while (try walker.next()) |entry| {
            if (entry.kind != .file) continue;
            const name = try std.fmt.allocPrint(files.arena, "{s}/{s}", .{ place, entry.path });
            try files.file_add(name, entry.dir, entry.basename);
        }
    }
};

fn fingerprint(files: []File) u128 {
    assert(files.len <= files_max);
    std.mem.sortUnstable(File, files, {}, File.before);
    var hash = Sha256.init(.{});
    hash.update(first_line);
    int_update(&hash, u32, files.len);
    for (files, 0..) |file, index| {
        // One name, one file: their order does not depend on the folder's.
        if (index > 0) assert(File.before({}, files[index - 1], file));
        int_update(&hash, u32, file.name.len);
        hash.update(file.name);
        int_update(&hash, u64, file.content.len);
        hash.update(file.content);
    }
    return digest_read(hash.finalResult());
}

fn int_update(hash: *Sha256, comptime Int: type, value: usize) void {
    var bytes: [@sizeOf(Int)]u8 = undefined;
    std.mem.writeInt(Int, &bytes, @intCast(value), .little);
    hash.update(&bytes);
}

fn digest_read(digest: [Sha256.digest_length]u8) u128 {
    const read = std.mem.readInt(u128, digest[0..16], .big);
    return if (read == 0) 1 else read;
}

const Sources = struct {
    project: []const u8,
    table: []const u8,
    actions: []const u8,
    adapter: []const u8,
};

fn sources_fingerprint(arena: std.mem.Allocator, sources: Sources) !u128 {
    var files: Files = .{ .arena = arena };
    try files.file_add("project.generated.zig", std.fs.cwd(), sources.project);
    try files.file_add("actions.generated.zig", std.fs.cwd(), sources.table);
    try files.folder_add("actions", sources.actions);
    try files.folder_add("adapter", sources.adapter);
    return fingerprint(files.found.items);
}

/// Write the fingerprint as the module the adapter imports.
pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const args = try std.process.argsAlloc(arena);
    if (args.len != 6) {
        std.debug.print("usage: fingerprint <project file> <table of actions> " ++
            "<folder of actions> <adapter's source> <output>\n", .{});
        return error.Usage;
    }
    const made = sources_fingerprint(arena, .{
        .project = args[1],
        .table = args[2],
        .actions = args[3],
        .adapter = args[4],
    }) catch |err| {
        std.debug.print("the actions' fingerprint: {s}; it takes at most {d} files of {d} bytes " ++
            "in all (files_max, bytes_max)\n", .{ @errorName(err), files_max, bytes_max });
        return err;
    };
    const text = try std.fmt.allocPrint(arena, "pub const handlers_fingerprint: u128 = " ++
        "0x{x:0>32};\n", .{made});
    try std.fs.cwd().writeFile(.{ .sub_path = args[5], .data = text });
}

const testing = std.testing;

test "fingerprint: a known answer, computed apart from this file" {
    // Python's hashlib over the bytes the top of this file says:
    //   h = lambda n, c: pack("<I", len(n)) + n + pack("<Q", len(c)) + c
    //   sha256(b"kissly zig actions fingerprint 1\n" + pack("<I", 2)
    //       + h(b"actions/a.zig", b"one") + h(b"project.generated.zig", b"")).digest()[:16]
    var files = [_]File{
        .{ .name = "project.generated.zig", .content = "" },
        .{ .name = "actions/a.zig", .content = "one" },
    };
    try testing.expectEqual(0xa22e9051b9db2e175a9e41a40a2e00a1, fingerprint(&files));
}

test "fingerprint: a digest that begins with zeros is not the unknown one" {
    var digest: [Sha256.digest_length]u8 = @splat(0);
    try testing.expectEqual(1, digest_read(digest));
    digest[15] = 2;
    try testing.expectEqual(2, digest_read(digest));
}

test "fingerprint: the same files agree wherever they are; one byte, one name, one file differ" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const Change = enum {
        none,
        action_byte,
        neighbour_byte,
        project_byte,
        table_byte,
        adapter_byte,
        name,
        one_more,
    };
    var first: u128 = 0;
    for ([_]Change{.none} ++ comptime std.enums.values(Change)) |change| {
        // A folder of its own each time: where they are is not hashed.
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();

        try tmp.dir.makePath("actions/deep");
        try tmp.dir.makePath("adapter");
        const neighbour = if (change == .name) "actions/deep/c.zig" else "actions/deep/b.zig";
        for ([_]struct { Change, []const u8 }{
            .{ .project_byte, "project" },
            .{ .table_byte, "table" },
            .{ .action_byte, "actions/a.zig" },
            .{ .neighbour_byte, neighbour },
            .{ .adapter_byte, "adapter/a.zig" },
        }) |file| {
            const byte, const path = file;
            const data = if (change == byte) "pub const a = 2;" else "pub const a = 1;";
            try tmp.dir.writeFile(.{ .sub_path = path, .data = data });
        }
        if (change == .one_more) {
            try tmp.dir.writeFile(.{ .sub_path = "actions/d.zig", .data = "" });
        }
        const root = try tmp.dir.realpathAlloc(arena, ".");
        const made = try sources_fingerprint(arena, .{
            .project = try std.fs.path.join(arena, &.{ root, "project" }),
            .table = try std.fs.path.join(arena, &.{ root, "table" }),
            .actions = try std.fs.path.join(arena, &.{ root, "actions" }),
            .adapter = try std.fs.path.join(arena, &.{ root, "adapter" }),
        });
        try testing.expect(made != 0);
        if (first == 0) first = made;
        try testing.expectEqual(change == .none, made == first);
    }
}
