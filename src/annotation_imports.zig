//! Where the imports of the handlers' copy are, and where each leads
//! (`framework/run/imports.json`): what the SDK compiles the copy by
//! (`packages/ts/src/compile.ts`), each file to one of its own. It writes
//! each import's path again, as that of the compiled file, and reads no
//! code to find it: the build's parser did, and resolved it
//! (`client_closure.zig`).
//!
//! An object: each file of code of the copy by its path, and its imports,
//! `{"start": 0, "end": 9, "file": "src/lib/rows.ts"}`, or `"package"` and
//! the name for a package's. `start` and `end` are bytes of the copy, the
//! string with its quotes. An `import type` is in none: it is no import
//! when the file runs.

const std = @import("std");
const assert = std.debug.assert;

const client_build = @import("client_build.zig");
const closure_reader = @import("client_closure.zig");

pub const file_name = "imports.json";

const Place = struct {
    start: u32,
    end: u32,
    file: ?[]const u8 = null,
    package: ?[]const u8 = null,
};

pub const Writer = struct {
    arena: std.mem.Allocator,
    out: std.ArrayListUnmanaged(u8) = .{},

    /// `member`, whose text is `source` in the project and `copy` in the
    /// copy, with `changes` between them.
    pub fn add(
        imports: *Writer,
        member: *const closure_reader.Member,
        source: []const u8,
        copy: []const u8,
        changes: []const client_build.Change,
    ) !void {
        // The Zig compiler reads its own.
        if (closure_reader.grammar_of(member.project_path) == null) return;
        assert(member.read.imports.len == member.leads.len);
        const out = imports.out.writer(imports.arena);
        try out.writeAll(if (imports.out.items.len == 0) "{\n" else ",\n");
        try std.json.stringify(member.project_path, .{}, out);
        try out.writeAll(": [");
        for (member.read.imports, member.leads, 0..) |import, lead, index| {
            const start = moved(import.span.start, changes);
            const end = start + (import.span.end - import.span.start);
            const text = copy[start..end];
            assert(std.mem.eql(u8, text, source[import.span.start..import.span.end]));
            assert(text.len >= 2);
            assert(text[0] == '"' or text[0] == '\'');
            assert(text[text.len - 1] == text[0]);
            if (index > 0) try out.writeAll(", ");
            try std.json.stringify(Place{
                .start = start,
                .end = end,
                .file = lead,
                .package = if (lead == null) import.text.? else null,
            }, .{ .emit_null_optional_fields = false }, out);
        }
        try out.writeAll("]");
    }

    /// Null: no file of the copy is one the SDK compiles.
    pub fn written(imports: *Writer) !?[]const u8 {
        if (imports.out.items.len == 0) return null;
        try imports.out.appendSlice(imports.arena, "\n}\n");
        return imports.out.items;
    }
};

/// Where the source's byte `at` is in the copy. It is in no change.
fn moved(at: u32, changes: []const client_build.Change) u32 {
    var result: u64 = at;
    for (changes) |change| {
        if (change.start > at) break;
        assert(change.end <= at);
        result = result + change.size - (change.end - change.start);
    }
    return @intCast(result);
}

test "annotation_imports: an import is found in the copy past what was written before it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const source = "import a from './a';\nconst page = `old`;\nexport * from \"pad/sub\";\n";
    const copy = "import k from \"k\";import a from './a';\nconst page = `a new one`;\n" ++
        "export * from \"pad/sub\";\n";
    const import_a = std.mem.indexOf(u8, source, "'./a'").?;
    const import_pad = std.mem.indexOf(u8, source, "\"pad").?;
    const old = std.mem.indexOf(u8, source, "old").?;
    const member: closure_reader.Member = .{
        .file = 0,
        .project_path = "src/page.ts",
        .page = true,
        .read = .{
            .items = &.{},
            .calls = &.{},
            .failure = null,
            .imports = &.{
                .{ .span = span(import_a, 5), .text = "./a" },
                .{ .span = span(import_pad, 9), .text = "pad/sub" },
            },
        },
        .leads = &.{ "src/a.ts", null },
    };
    var imports: Writer = .{ .arena = arena_state.allocator() };
    try imports.add(&member, source, copy, &.{
        .{ .start = 0, .end = 0, .size = 18 },
        .{ .start = @intCast(old), .end = @intCast(old + 3), .size = 9 },
    });
    const text = (try imports.written()).?;
    try std.testing.expectEqualStrings("{\n\"src/page.ts\": [" ++
        "{\"start\":32,\"end\":37,\"file\":\"src/a.ts\"}, " ++
        "{\"start\":79,\"end\":88,\"package\":\"pad/sub\"}]\n}\n", text);
}

fn span(start: usize, size: usize) @import("build_diagnostic.zig").Span {
    return .{ .start = @intCast(start), .end = @intCast(start + size) };
}
