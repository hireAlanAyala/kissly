//! A struct one Rust file of a project declares and another names: a row,
//! or an action's data.
//!
//! An action's lifecycles, its statuses and the struct of its reads are of
//! its own file (`annotation_rust_reads.zig`). Its rows and its data may be
//! structs of another, brought in by one written form:
//!
//!     use crate::list_items::ItemRow;
//!     use crate::list_items::{item, ItemRow};
//!
//! The build follows such a name to the file that declares it, and reads
//! the struct there. Any other way to name one (`as`, `*`, `super`, a path
//! written in place) is refused, by what is written and where, and only
//! where the build has to read the type: every other `use` is the Rust
//! compiler's alone.
//!
//! A struct is read with the file that declares it: its fields' types are
//! tokens of that file, and names in them are what that file's own `use`s
//! say they are.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const diagnostic = @import("build_diagnostic.zig");
const rust = @import("annotation_rust.zig");
const scanner = @import("annotation_scanner.zig");

const Field = rust.Field;
const File = rust.File;
const Range = rust.Range;
const Span = diagnostic.Span;
const Error = error{OutOfMemory};

/// One name a `use` at the top of a file brings in, or one `*` of it.
pub const Use = struct {
    /// What is written, from its first name, without `*` or `as`.
    path: []const []const u8,
    /// The name it has in this file; null for `*`.
    name: ?[]const u8,
    /// By `as`.
    renamed: bool,
    /// Where it is written: in braces, its own part of them.
    at: Range,
};

/// The most braces in braces of a `use` that are read. What it bounds:
/// the stack. Why this number: far more than a person writes. A name
/// deeper in is not seen, and a type by that name is refused as unread.
const use_depth_max = 16;

/// What the `use` item brings in whose tokens, after `use` and before `;`,
/// are `range`.
pub fn use_read(
    arena: std.mem.Allocator,
    file: *const File,
    range: Range,
    uses: *std.ArrayList(Use),
) Error!void {
    return tree_read(arena, file, &.{}, range, 0, uses);
}

fn tree_read(
    arena: std.mem.Allocator,
    file: *const File,
    before: []const []const u8,
    range: Range,
    depth: u32,
    uses: *std.ArrayList(Use),
) Error!void {
    if (depth > use_depth_max) return;
    var path = std.ArrayList([]const u8).init(arena);
    try path.appendSlice(before);
    var at = range.start;
    if (file.is(at, "::")) at += 1;
    while (at < range.end) {
        if (file.is(at, "{")) {
            const close = file.close_of(at, range);
            const inner: Range = .{ .start = at + 1, .end = close - 1 };
            if (close != range.end or inner.end < inner.start) return;
            for (try file.parts(arena, inner, false)) |part| {
                try tree_read(arena, file, path.items, part, depth + 1, uses);
            }
            return;
        }
        if (file.is(at, "*") and at + 1 == range.end) {
            return uses.append(.{
                .path = path.items,
                .name = null,
                .renamed = false,
                .at = range,
            });
        }
        if (file.tokens[at].tag != .name) return;
        // `crate::orders::{self}` is `crate::orders`.
        const itself = path.items.len > 0 and file.is(at, "self");
        if (!itself) try path.append(file.word(at));
        at += 1;
        const renamed = file.is(at, "as") and at + 2 == range.end;
        if (at == range.end or renamed) {
            return uses.append(.{
                .path = path.items,
                .name = if (renamed) file.word(at + 1) else path.items[path.items.len - 1],
                .renamed = renamed,
                .at = range,
            });
        }
        if (!file.is(at, "::")) return;
        at += 1;
    }
}

/// Whether `word` begins a path from a place in the program itself.
fn program_word(word: []const u8) bool {
    for ([_][]const u8{ "crate", "super", "self" }) |known| {
        if (std.mem.eql(u8, word, known)) return true;
    }
    return false;
}

/// `path` of `file` from `crate`, `super` or `self`, which is how each path
/// to the project's own begins: a first name that a `use` of the file
/// brought in is put in full. Null for any other path, `std::..` or the
/// SDK's.
fn path_whole(
    arena: std.mem.Allocator,
    file: *const File,
    path: []const []const u8,
) Error!?[]const []const u8 {
    var whole = path;
    // Each step takes a `use` of the file; more steps go round.
    for (0..file.uses.len + 1) |_| {
        if (whole.len == 0) return null;
        if (program_word(whole[0])) return whole;
        const brought = for (file.uses) |use| {
            const name = use.name orelse continue;
            if (std.mem.eql(u8, name, whole[0])) break use.path;
        } else return null;
        whole = try std.mem.concat(arena, []const u8, &.{ brought, whole[1..] });
    }
    return null;
}

/// A type that is a path written in place, `crate::list_items::ItemRow`,
/// to something of the project's own.
pub fn path_in_place(
    arena: std.mem.Allocator,
    file: *const File,
    range: Range,
) Error!bool {
    if (range.len() < 3) return false;
    var path = std.ArrayList([]const u8).init(arena);
    for (range.start..range.end, 0..) |at, index| {
        if (index % 2 == 1) {
            if (!file.is(at, "::")) return false;
        } else {
            if (file.tokens[at].tag != .name) return false;
            try path.append(file.word(at));
        }
    }
    if (range.len() % 2 == 0) return false;
    return try path_whole(arena, file, path.items) != null;
}

/// Whether a file declares `name` as a type that is no struct. A type of
/// that name in a block of the file counts too: the Rust compiler then says
/// what a `*` was used for, and nothing is misread.
fn declares(file: *const File, name: []const u8) bool {
    for (0..file.tokens.len) |at| {
        for ([_][]const u8{ "enum", "type", "union" }) |word| {
            if (file.is(at, word) and file.is(at + 1, name)) return true;
        }
    }
    return false;
}

/// Whether a file declares `name` as another name of a type.
fn aliases(file: *const File, name: []const u8) bool {
    for (0..file.tokens.len) |at| {
        if (file.is(at, "type") and file.is(at + 1, name)) return true;
    }
    return false;
}

/// A struct with named fields, and the file that declares it.
pub const Type = struct {
    file_index: u16,
    name: []const u8,
    fields: []const Field,

    pub fn same(a: Type, b: Type) bool {
        return a.file_index == b.file_index and std.mem.eql(u8, a.name, b.name);
    }
};

/// A way of naming a struct that the build does not follow.
pub const Refused = struct {
    kind: diagnostic.Kind,
    /// What is written, and the file it is in.
    file_index: u16,
    span: Span,
    /// What the kind's words are filled with.
    name: []const u8,
    /// Where the file names the type, when that is not at `span`.
    read_at: ?Span,
};

pub const Found = union(enum) {
    type: Type,
    /// A struct of the file itself, without named fields.
    unread,
    /// Nothing that the build knows for one of the project's structs.
    none,
    refused: Refused,
};

/// The project's Rust files, read once.
pub const Project = struct {
    arena: std.mem.Allocator,
    /// By the scan's index; null for a file of another language.
    files: []const ?File,
    /// The module each is, `orders/list`; empty for one of another language.
    modules: []const []const u8,

    pub fn read(
        arena: std.mem.Allocator,
        scan_dir: []const u8,
        codes: []const scanner.CodeRecord,
    ) Error!Project {
        const files = try arena.alloc(?File, codes.len);
        const modules = try arena.alloc([]const u8, codes.len);
        for (codes, files, modules) |code, *file, *module| {
            const is_rust = rust.rust_file(code.path);
            file.* = if (is_rust) try rust.file_read(arena, code.code) else null;
            module.* = if (is_rust) module_of(scan_dir, code.path) else "";
        }
        return .{ .arena = arena, .files = files, .modules = modules };
    }

    pub fn file_at(project: *const Project, file_index: u16) *const File {
        return &project.files[file_index].?;
    }

    fn module_find(project: *const Project, module: []const u8) ?u16 {
        if (module.len == 0) return null;
        for (project.modules, 0..) |known, index| {
            if (std.mem.eql(u8, known, module)) return @intCast(index);
        }
        return null;
    }

    /// What the type at `range` of a file names.
    pub fn find(project: *const Project, file_index: u16, range: Range) Error!Found {
        assert(range.len() > 0);
        const file = project.file_at(file_index);
        const name = file.named(range) orelse {
            if (!try path_in_place(project.arena, file, range)) return .none;
            return .{ .refused = .{
                .kind = .rust_struct_use_form,
                .file_index = file_index,
                .span = file.span_of(range),
                .name = "a path written in place of a name",
                .read_at = null,
            } };
        };
        if (file.struct_find(name)) |found| {
            const fields = found.fields orelse return .unread;
            return .{ .type = .{ .file_index = file_index, .name = name, .fields = fields } };
        }
        const at = file.span_of(range);
        for (file.uses) |use| {
            const brought = use.name orelse continue;
            if (std.mem.eql(u8, brought, name)) return project.use_find(file_index, use, at);
        }
        // A `*` gives no name the file declares itself, and not the SDK's.
        if (declares(file, name) or std.mem.eql(u8, name, "NoData")) return .none;
        for (file.uses) |use| {
            if (use.name != null) continue;
            const whole = try path_whole(project.arena, file, use.path) orelse continue;
            const module = try project.module_named(file_index, whole) orelse continue;
            const other = project.module_find(module) orelse continue;
            // One that is not `pub` is not brought in.
            const found = project.file_at(other).struct_find(name) orelse continue;
            if (!found.public) continue;
            return project.use_refused(
                .rust_struct_use_form,
                file_index,
                use,
                at,
                "`*` names nothing that it brings in",
            );
        }
        return .none;
    }

    /// The struct a `use` by a name brings in, for the type at `at`.
    fn use_find(project: *const Project, file_index: u16, use: Use, at: Span) Error!Found {
        const arena = project.arena;
        const file = project.file_at(file_index);
        if (try path_whole(arena, file, use.path) == null) return .none;
        const form: []const u8 = if (use.renamed)
            "`as` gives it another name"
        else if (!std.mem.eql(u8, use.path[0], "crate"))
            try std.fmt.allocPrint(arena, "begins with `{s}`, not with `crate`", .{use.path[0]})
        else
            "";
        if (form.len > 0) {
            return project.use_refused(.rust_struct_use_form, file_index, use, at, form);
        }
        // `use crate;` with no more is not Rust.
        if (use.path.len < 2) return .none;

        const name = use.path[use.path.len - 1];
        const module = try std.mem.join(arena, "/", use.path[1 .. use.path.len - 1]);
        const why = why: {
            if (module.len == 0) {
                break :why try std.fmt.allocPrint(arena, "names no file before `{s}`", .{name});
            }
            const other_index = project.module_find(module) orelse {
                break :why try std.fmt.allocPrint(arena, "there is no `src/{s}.rs`", .{module});
            };
            const other = project.file_at(other_index);
            if (other.struct_find(name)) |found| {
                if (found.fields) |fields| return .{ .type = .{
                    .file_index = other_index,
                    .name = name,
                    .fields = fields,
                } };
                break :why try std.fmt.allocPrint(
                    arena,
                    "`{s}` is no plain struct with named fields in `src/{s}.rs`",
                    .{ name, module },
                );
            }
            if (other.enum_find(name) != null) break :why try std.fmt.allocPrint(
                arena,
                "`{s}` is an enum in `src/{s}.rs`",
                .{ name, module },
            );
            // A name for another type, `pub type Cents = i64;`, is the Rust
            // compiler's to read: a field of it is read as what it names.
            if (aliases(other, name)) return .none;
            const again = for (other.uses) |other_use| {
                const brought = other_use.name orelse continue;
                if (std.mem.eql(u8, brought, name)) break true;
            } else false;
            if (again) break :why try std.fmt.allocPrint(
                arena,
                "`src/{s}.rs` does not declare `{s}`: it brings it in itself",
                .{ module, name },
            );
            break :why try std.fmt.allocPrint(
                arena,
                "`src/{s}.rs` declares no struct `{s}`",
                .{ module, name },
            );
        };
        return project.use_refused(.rust_struct_use_unread, file_index, use, at, why);
    }

    fn use_refused(
        project: *const Project,
        kind: diagnostic.Kind,
        file_index: u16,
        use: Use,
        at: Span,
        name: []const u8,
    ) Found {
        return .{ .refused = .{
            .kind = kind,
            .file_index = file_index,
            .span = project.file_at(file_index).span_of(use.at),
            .name = name,
            .read_at = at,
        } };
    }

    /// The module a whole path names, seen from a file: null for one above
    /// the program's top.
    fn module_named(
        project: *const Project,
        file_index: u16,
        whole: []const []const u8,
    ) Error!?[]const u8 {
        assert(program_word(whole[0]));
        var parts = std.ArrayList([]const u8).init(project.arena);
        if (!std.mem.eql(u8, whole[0], "crate")) {
            var own = std.mem.splitScalar(u8, project.modules[file_index], '/');
            while (own.next()) |part| try parts.append(part);
        }
        for (whole) |word| {
            if (std.mem.eql(u8, word, "super")) {
                if (parts.pop() == null) return null;
            } else if (!program_word(word)) try parts.append(word);
        }
        return try std.mem.join(project.arena, "/", parts.items);
    }
};

/// A file's path from the folder of actions, and that without its ending:
/// the module it is.
pub fn relative_path(scan_dir: []const u8, path: []const u8) []const u8 {
    const folder = std.mem.trimRight(u8, scan_dir, "/");
    if (std.mem.startsWith(u8, path, folder) and path.len > folder.len and
        path[folder.len] == '/') return path[folder.len + 1 ..];
    return path;
}

pub fn module_of(scan_dir: []const u8, path: []const u8) []const u8 {
    assert(rust.rust_file(path));
    const relative = relative_path(scan_dir, path);
    return relative[0 .. relative.len - ".rs".len];
}

// =====================================================================
// Tests
// =====================================================================

test "uses: each name a file's `use`s bring in, and where it is written" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const source =
        \\use kissly::prelude::*;
        \\pub use crate::a::Row;
        \\use crate::{b::{self, Two as Other}, worker, c::d::{Deep,},};
        \\use ::std::fmt;
        \\fn f() -> impl Sized + use<> { use crate::inside::Hidden; }
        \\mod inner { use crate::inside::Hidden; }
    ;
    const file = try rust.file_read(arena, source);
    var said = std.ArrayList(u8).init(arena);
    for (file.uses) |use| try said.writer().print("{s} = {s}{s} at {s}\n", .{
        use.name orelse "*",
        try std.mem.join(arena, "::", use.path),
        if (use.renamed) " renamed" else "",
        file.text(use.at),
    });
    try testing.expectEqualStrings(
        \\* = kissly::prelude at kissly::prelude::*
        \\Row = crate::a::Row at crate::a::Row
        \\b = crate::b at self
        \\Other = crate::b::Two renamed at Two as Other
        \\worker = crate::worker at worker
        \\Deep = crate::c::d::Deep at Deep
        \\fmt = std::fmt at ::std::fmt
        \\
    , said.items);
}

test "uses: what is no Rust is left to its compiler, and ends" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_][]const u8{
        "use",                "use ;",          "use {",        "use crate::{a",
        "use crate::a as",    "use crate::a b", "use crate::",  "use crate::*::a;",
        "use " ++ "{" ** 400, "use 'a::b;",     "use {}} a::b",
    }) |source| {
        const file = try rust.file_read(arena, source);
        for (file.uses) |use| try testing.expect(use.at.end <= file.tokens.len);
    }
    // Two that name each other.
    const source = "use a::b; use b::a; struct Data { row: b::Row }";
    const file = try rust.file_read(arena, source);
    const field = file.struct_find("Data").?.fields.?[0];
    try testing.expect(!try path_in_place(arena, &file, field.type));
}

/// What the type `range_of` finds in the first file is, in words.
fn test_found(
    arena: std.mem.Allocator,
    uses: []const u8,
    written: []const u8,
) ![]const u8 {
    const source = try std.fmt.allocPrint(arena, "{s}\nstruct Data {{ field: {s} }}\n" ++
        "struct Own {{ a: i64 }}\nstruct Pair(i64);\n", .{ uses, written });
    const codes = [_]scanner.CodeRecord{
        .{ .path = "src/list/page.rs", .code = source },
        .{ .path = "src/rows.rs", .code = 
        \\use crate::list::deep::Deep;
        \\pub struct Row { pub id: Id }
        \\pub struct Pair(i64);
        \\pub struct Of<T> { t: T }
        \\pub enum Status { Ok }
        \\pub type Cents = i64;
        \\struct Id { hidden: i64 }
        \\pub struct Kind { a: i64 }
        },
        .{ .path = "src/list/deep.rs", .code = "pub struct Deep { pub row: Row }" },
        .{ .path = "src/list/other.ts", .code = "struct Row { a: i64 }" },
    };
    const project = try Project.read(arena, "src", &codes);
    const field = project.file_at(0).struct_find("Data").?.fields.?[0];
    return switch (try project.find(0, field.type)) {
        .type => |found| std.fmt.allocPrint(arena, "{s} of {s}, {d} fields", .{
            found.name, codes[found.file_index].path, found.fields.len,
        }),
        .unread => "unread",
        .none => "none",
        .refused => |refused| refused: {
            if (refused.read_at) |at| try testing.expectEqualStrings(written, at.text(source));
            break :refused std.fmt.allocPrint(arena, "{s} at {s}: {s}", .{
                @tagName(refused.kind), refused.span.text(source), refused.name,
            });
        },
    };
}

test "find: a struct of another file by the one form, and each other by what it is" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const form = "rust_struct_use_form at ";
    const unread = "rust_struct_use_unread at ";
    for ([_][3][]const u8{
        .{ "", "Own", "Own of src/list/page.rs, 1 fields" },
        .{ "", "Pair", "unread" },
        .{ "", "Row", "none" },
        .{ "use crate::rows::Row;", "Row", "Row of src/rows.rs, 1 fields" },
        .{ "use crate::rows::{help, Row};", "Row", "Row of src/rows.rs, 1 fields" },
        .{ "use crate::{rows::{help, Row}};", "Row", "Row of src/rows.rs, 1 fields" },
        .{ "use crate::list::deep::Deep;", "Deep", "Deep of src/list/deep.rs, 1 fields" },
        // Its own struct is the file's, whatever else is brought in.
        .{ "use crate::rows::*;", "Own", "Own of src/list/page.rs, 1 fields" },
        // Ways of writing it that are refused, each at its own text.
        .{
            "use crate::rows::Row as R;",
            "R",
            form ++ "crate::rows::Row as R: `as` gives it another name",
        },
        .{
            "use crate::rows::{help, Row as R};",
            "R",
            form ++ "Row as R: `as` gives it another name",
        },
        .{
            "use crate::rows::*;",
            "Row",
            form ++ "crate::rows::*: `*` names nothing that it brings in",
        },
        .{
            "use super::deep::*;",
            "Deep",
            form ++ "super::deep::*: `*` names nothing that it brings in",
        },
        .{
            "use super::super::rows::Row;",
            "Row",
            form ++ "super::super::rows::Row: begins with `super`, not with `crate`",
        },
        .{
            "use self::inner::Row;",
            "Row",
            form ++ "self::inner::Row: begins with `self`, not with `crate`",
        },
        .{
            "use crate::rows;\nuse rows::Row;",
            "Row",
            form ++ "rows::Row: begins with `rows`, not with `crate`",
        },
        .{
            "",
            "crate::rows::Row",
            form ++ "crate::rows::Row: a path written in place of a name",
        },
        .{
            "use crate::rows;",
            "rows::Row",
            form ++ "rows::Row: a path written in place of a name",
        },
        // What is no struct with named fields there.
        .{
            "use crate::gone::Row;",
            "Row",
            unread ++ "crate::gone::Row: there is no `src/gone.rs`",
        },
        // A file of another language is no module.
        .{
            "use crate::list::other::Row;",
            "Row",
            unread ++ "crate::list::other::Row: there is no `src/list/other.rs`",
        },
        .{ "use crate::Row;", "Row", unread ++ "crate::Row: names no file before `Row`" },
        .{
            "use crate::rows::Gone;",
            "Gone",
            unread ++ "crate::rows::Gone: `src/rows.rs` declares no struct `Gone`",
        },
        .{
            "use crate::rows::Status;",
            "Status",
            unread ++ "crate::rows::Status: `Status` is an enum in `src/rows.rs`",
        },
        .{
            "use crate::rows::Of;",
            "Of",
            unread ++ "crate::rows::Of: `Of` is no plain struct with named fields in " ++
                "`src/rows.rs`",
        },
        .{
            "use crate::rows::Deep;",
            "Deep",
            unread ++ "crate::rows::Deep: `src/rows.rs` does not declare `Deep`: it brings it " ++
                "in itself",
        },
        // What a `*` does not bring in: one that is not `pub`, and a name
        // that the file has for a type of its own.
        .{ "use crate::rows::*;", "Id", "none" },
        .{ "use crate::rows::*;\nenum Kind { A }", "Kind", "none" },
        .{ "use crate::rows::*;\ntype Row = i64;", "Row", "none" },
        // Another name of a type is the Rust compiler's to read.
        .{ "use crate::rows::Cents;", "Cents", "none" },
        // Not the project's: the Rust compiler's to say.
        .{ "use std::rc::Rc as Row;", "Row", "none" },
        .{ "", "std::string::String", "none" },
        .{ "use crate::rows::*;", "String", "none" },
        .{ "use super::super::super::*;", "Row", "none" },
        .{ "use crate::gone::*;", "Row", "none" },
        .{ "", "(i64, i64)", "none" },
    }) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], case[1] });
        try testing.expectEqualStrings(case[2], try test_found(arena, case[0], case[1]));
    }
}
