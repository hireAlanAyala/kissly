//! What Zig's compiler says of a developer's own code (Rust's:
//! `compiler_said_rust.zig`), without what it says
//! of itself: the steps of our build, the command that it was, some 4 KiB
//! of paths, and which functions of the framework called the developer's.
//! They come after the error, so a terminal shows them in its place.
//!
//! A line is left out because its form is known, never because it is not.
//! When nothing is left that names a place, the fault is not in the
//! developer's code, and all of it is said (`end`).

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

/// The most of what was left out that is kept to be said after all. What
/// it bounds: this process's memory. Why this number: two commands and
/// two trees are 16 KiB.
pub const left_out_max = 256 * 1024;

pub const Filter = struct {
    arena: std.mem.Allocator,
    left_out: std.ArrayListUnmanaged(u8) = .empty,
    /// The errors said, each at a place.
    errors: u32 = 0,
    /// The line to come is the command that failed.
    command_next: bool = false,
    /// `referenced by:`, which is said when a line under it is.
    references: ?[]const u8 = null,
    under_references: bool = false,

    /// Whole lines, as the compiler wrote them, colours and all.
    pub fn lines(filter: *Filter, writer: anytype, text: []const u8) !void {
        var rest = text;
        while (rest.len > 0) {
            const size = if (std.mem.indexOfScalar(u8, rest, '\n')) |at| at + 1 else rest.len;
            const line = rest[0..size];
            rest = rest[size..];
            var said: std.ArrayListUnmanaged(u8) = .empty;
            defer said.deinit(filter.arena);

            // The copy that was compiled is not the developer's file.
            try stdx.copied_path.write(said.writer(filter.arena), line);
            if (try filter.wanted(said.items)) {
                if (filter.references) |header| try writer.writeAll(header);
                filter.references = null;
                try writer.writeAll(said.items);
            } else if (filter.left_out.items.len + said.items.len <= left_out_max) {
                try filter.left_out.appendSlice(filter.arena, said.items);
            }
        }
    }

    fn wanted(filter: *Filter, line: []const u8) !bool {
        const plain = try colours_removed(filter.arena, line);
        const words = std.mem.trim(u8, plain, " \r\n");
        if (filter.command_next) {
            filter.command_next = false;
            return false;
        }
        if (filter.under_references and std.mem.startsWith(u8, plain, "    ")) {
            return std.mem.indexOf(u8, words, ": src/") != null or
                std.mem.indexOf(u8, words, ": plugins/") != null;
        }
        filter.under_references = false;
        filter.references = null;
        if (std.mem.eql(u8, words, "referenced by:")) {
            filter.under_references = true;
            filter.references = try filter.arena.dupe(u8, line);
            return false;
        }
        for ([_][]const u8{
            "error: the following command failed with ",
            "error: the following build command failed with ",
        }) |command| {
            if (!std.mem.startsWith(u8, words, command)) continue;
            filter.command_next = true;
            return false;
        }
        // The tree of our build's steps, before the errors and after.
        if (std.mem.eql(u8, words, "install")) return false;
        if (std.mem.startsWith(u8, words, "+- ")) return false;
        if (std.mem.startsWith(u8, words, "Build Summary: ")) return false;
        if (std.mem.endsWith(u8, words, " transitive failure")) return false;
        if (error_placed(words)) filter.errors += 1;
        return true;
    }

    /// After the last line, when the compiler `failed`: how many errors
    /// there are, as the build says of its own, or all that was left out.
    pub fn end(filter: *Filter, writer: anytype, failed: bool) !void {
        if (!failed) return;
        if (filter.errors == 0) return writer.writeAll(filter.left_out.items);
        try writer.print("\nerror: the build stopped: {d} {s}, in the words of Zig's compiler\n", .{
            filter.errors,
            if (filter.errors == 1) "error" else "errors",
        });
    }
};

/// Whether a line is an error at a place: `src/a.zig:66:18: error: ...`.
fn error_placed(line: []const u8) bool {
    const at = std.mem.indexOf(u8, line, ": error: ") orelse return false;
    return at > 0 and std.ascii.isDigit(line[at - 1]);
}

/// `line` without the codes that colour it: `ESC [ ... m`.
pub fn colours_removed(arena: std.mem.Allocator, line: []const u8) ![]const u8 {
    const plain = try arena.alloc(u8, line.len);
    var len: usize = 0;
    var at: usize = 0;
    while (at < line.len) {
        if (std.mem.startsWith(u8, line[at..], "\x1b[")) {
            at += "\x1b[".len;
            while (at < line.len and !std.ascii.isAlphabetic(line[at])) at += 1;
            at = @min(at + 1, line.len);
            continue;
        }
        plain[len] = line[at];
        len += 1;
        at += 1;
    }
    assert(len <= line.len);
    return plain[0..len];
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn filter_test(text: []const u8, expected: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var said: std.ArrayListUnmanaged(u8) = .empty;
    var filter: Filter = .{ .arena = arena };
    try filter.lines(said.writer(arena), text);
    try filter.end(said.writer(arena), true);
    try testing.expectEqualStrings(expected, said.items);
}

const after =
    \\error: the following command failed with 1 compilation errors:
    \\/home/a/zig build-exe /home/a/cache/libsidecar_core.a -OReleaseSafe
    \\Build Summary: 9/12 steps succeeded; 1 failed
    \\install transitive failure
    \\+- install actions, without the builder's folders transitive failure
    \\   +- zig build-exe actions ReleaseSafe x86_64-linux-gnu.2.28 1 errors
    \\error: the following build command failed with exit code 1:
    \\/home/a/cache/build /home/a/zig --seed 0xc3bf13f
    \\
;

test "compiler said: the developer's error, and not the build it was in" {
    try filter_test(
        \\install
        \\+- install actions, without the builder's folders
        \\   +- zig build-exe actions ReleaseSafe x86_64-linux-gnu.2.28 1 errors
        \\src/a.zig:66:18: error: no field named 'nme' in struct 'src.a.Data'
        \\    if (ctx.data.nme.len == 0) return .{ .status = .name_missing };
        \\                 ^~~
        \\src/a.zig:16:18: note: struct declared here
        \\pub const Data = struct { name: []const u8 };
        \\                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~
        \\referenced by:
        \\    action_run__anon_34069: /home/a/source/packages/zig/src/adapter.zig:598:70
        \\    11 reference(s) hidden; use '-freference-trace=13' to see all references
        \\
    ++ after,
        \\src/a.zig:66:18: error: no field named 'nme' in struct 'src.a.Data'
        \\    if (ctx.data.nme.len == 0) return .{ .status = .name_missing };
        \\                 ^~~
        \\src/a.zig:16:18: note: struct declared here
        \\pub const Data = struct { name: []const u8 };
        \\                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~
        \\
        \\error: the build stopped: 1 error, in the words of Zig's compiler
        \\
    );
}

test "compiler said: where the developer's own code comes to it, colours kept" {
    try filter_test("\x1b[1m/home/a/zig/lib/std/fmt.zig:492:5: \x1b[31;1merror: \x1b[0mno {s}\n" ++
        "referenced by:\n" ++
        "    print: /home/a/zig/lib/std/io.zig:3:4\n" ++
        "    render: src/a.zig:87:36\n" ++
        "    ask: plugins/login/ask.zig:9:1\n" ++
        "    12 reference(s) hidden; use '-freference-trace=14' to see all references\n" ++
        "src/a.zig:1:2: error: b\n" ++ after, "\x1b[1m/home/a/zig/lib/std/fmt.zig:492:5: " ++
        "\x1b[31;1merror: \x1b[0mno {s}\n" ++
        "referenced by:\n" ++
        "    render: src/a.zig:87:36\n" ++
        "    ask: plugins/login/ask.zig:9:1\n" ++
        "src/a.zig:1:2: error: b\n" ++
        "\nerror: the build stopped: 2 errors, in the words of Zig's compiler\n");
}

test "compiler said: a failure with no place is said whole" {
    try filter_test("error: unable to write: NoSpaceLeft\n" ++ after, "error: unable to write: " ++
        "NoSpaceLeft\n" ++ after);
}
