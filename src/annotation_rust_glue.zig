//! The Rust program of a project's actions, as the build writes it: a
//! package the Rust compiler is given (`--actions-rust=<folder>`).
//!
//! No macro reads an action. The build reads it (`annotation_rust.zig`) and
//! writes plain files a person can open:
//!
//! - `src/<file>.rs`: a copy of each file of the project's as it runs (its
//!   pages compiled, `annotation_client.zig`), all code on its line, with
//!   one line after its last that declares the glue as a module inside it,
//!   which is how the glue reaches the file's private types;
//! - `src/<file>.glue.rs`: the glue of that file's actions: the readers and
//!   writers of their types, the reads the build found in each prefetch,
//!   and a function that hands the lifecycles to the SDK;
//! - `src/main.rs`: the modules, the table of actions, and `main`;
//! - `Cargo.toml`, which names the SDK as the folder `sdk` beside it: who
//!   runs the compiler puts it there.
//!
//! What the build cannot read of an action is written in the glue as a
//! `compile_error!` that names the developer's file and line, so the Rust
//! compiler says it with its own refusals.

const std = @import("std");
const assert = std.debug.assert;

const annotation_client = @import("annotation_client.zig");
const binding = @import("annotation_binding.zig");
const http = @import("dte/http.zig");
const product = @import("product.zig");
const rust = @import("annotation_rust.zig");
const route_table = @import("dte/route_table.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const File = rust.File;
const Range = rust.Range;

pub const Options = struct {
    /// The folder the package is written in.
    out_dir: []const u8,
    /// The folder the actions were read from, as the scan was given it.
    scan_dir: []const u8,
    /// The project file the scan wrote, whose digest the program states.
    project_path: []const u8,
    /// Null: the framework's own.
    body_max: ?u32,
    /// The compiled pages. Null: the scan compiles none, and each file is
    /// copied as it is written.
    client: ?annotation_client.Result,
};

/// Write the package. Nothing is written for a project with no Rust.
pub fn write(
    allocator: std.mem.Allocator,
    options: Options,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
    files: []const scanner.FileRecord,
    registry: []const scanner.OperationEntry,
    targets: []const scanner.WorkerTarget,
) !void {
    // The scan's files begin with those it read code of, in their order.
    assert(codes.len <= files.len);
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var out = try std.fs.cwd().makeOpenPath(options.out_dir, .{});
    defer out.close();

    try out.makePath("src");

    var modules = std.ArrayList([]const u8).init(arena);
    var assertions = std.ArrayList(u8).init(arena);
    var operations = std.ArrayList(u8).init(arena);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for (codes, files[0..codes.len], 0..) |code, source, index| {
        assert(std.mem.eql(u8, code.path, source.path));
        if (!rust.rust_file(code.path)) continue;
        const relative = relative_path(options.scan_dir, code.path);
        const module = relative[0 .. relative.len - ".rs".len];
        try modules.append(module);
        const compiled = if (options.client) |client|
            annotation_client.copy_of(client, @intCast(index))
        else
            null;
        const content = compiled orelse source.content;
        hash.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, relative.len)));
        hash.update(relative);
        hash.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, content.len)));
        hash.update(content);

        const file = try rust.file_read(arena, code.code);
        try assertions_write(arena, &assertions, &file, relative);
        const glue = try glue_text(arena, .{
            .file = &file,
            .file_index = @intCast(index),
            .relative = relative,
            .module = module,
            .annotations = annotations,
            .registry = registry,
            .targets = targets,
            .operations = &operations,
        });
        const glue_name = try std.fmt.allocPrint(arena, "{s}.glue.rs", .{
            std.fs.path.basename(module),
        });
        const added = "{s}{s}#[path = \"{s}\"]\npub(crate) mod __sdk;\n";
        const copy = try std.fmt.allocPrint(arena, added, .{
            content,
            if (std.mem.endsWith(u8, content, "\n")) "" else "\n",
            glue_name,
        });
        const copy_path = try std.fs.path.join(arena, &.{ "src", relative });
        if (std.fs.path.dirname(copy_path)) |folder| try out.makePath(folder);
        try out.writeFile(.{ .sub_path = copy_path, .data = copy });
        try out.writeFile(.{
            .sub_path = try std.fs.path.join(arena, &.{
                "src", std.fs.path.dirname(relative) orelse "", glue_name,
            }),
            .data = glue,
        });
    }
    if (modules.items.len == 0) return;

    var digest: [32]u8 = undefined;
    hash.final(&digest);
    const fingerprint = @max(1, std.mem.readInt(u128, digest[0..16], .little));
    const main = try main_text(arena, .{
        .modules = modules.items,
        .assertions = assertions.items,
        .operations = operations.items,
        .annotations = annotations,
        .registry = registry,
        .body_max = options.body_max orelse http.body_max,
        .fingerprint = fingerprint,
        .build_digest = try build_digest_read(arena, options.project_path),
    });
    try out.writeFile(.{ .sub_path = "src/main.rs", .data = main });
    try out.writeFile(.{ .sub_path = "Cargo.toml", .data = manifest });
}

const manifest =
    "# Written by the build: do not edit.\n" ++
    "#\n" ++
    "# The project's Rust actions as one program. `sdk` is the SDK's folder,\n" ++
    "# put beside this file by who runs the compiler.\n" ++
    "\n" ++
    "[package]\n" ++
    "name = \"actions\"\n" ++
    "version = \"0.0.0\"\n" ++
    "edition = \"2024\"\n" ++
    "publish = false\n" ++
    "\n" ++
    "[[bin]]\n" ++
    "name = \"actions\"\n" ++
    "path = \"src/main.rs\"\n" ++
    "\n" ++
    "[dependencies]\n" ++
    product.package ++ " = { path = \"sdk\" }\n" ++
    "\n" ++
    "# A lifecycle's panic fails its request and the process answers the next.\n" ++
    "[profile.dev]\n" ++
    "panic = \"unwind\"\n" ++
    "\n" ++
    "[profile.release]\n" ++
    "panic = \"unwind\"\n" ++
    "\n" ++
    "[workspace]\n";

const glue_path = product.package ++ "::__sdk_glue";

fn relative_path(scan_dir: []const u8, path: []const u8) []const u8 {
    const folder = std.mem.trimRight(u8, scan_dir, "/");
    if (std.mem.startsWith(u8, path, folder) and path.len > folder.len and
        path[folder.len] == '/') return path[folder.len + 1 ..];
    return path;
}

/// `pub const build_digest: u128 = 0x...;` of the project file.
fn build_digest_read(arena: std.mem.Allocator, project_path: []const u8) !u128 {
    const text = try std.fs.cwd().readFileAlloc(arena, project_path, 64 * 1024 * 1024);
    const before = "pub const build_digest: u128 = 0x";
    const start = (std.mem.lastIndexOf(u8, text, before) orelse return error.BuildDigestMissing) +
        before.len;
    const end = std.mem.indexOfScalarPos(u8, text, start, ';') orelse
        return error.BuildDigestMissing;
    return std.fmt.parseInt(u128, text[start..end], 16) catch error.BuildDigestMissing;
}

/// The lines of the file's assertions, for the table the SDK tells a
/// failed one by.
fn assertions_write(
    arena: std.mem.Allocator,
    text: *std.ArrayList(u8),
    file: *const File,
    relative: []const u8,
) !void {
    var lines = std.ArrayList(u32).init(arena);
    for (0..file.tokens.len) |at| {
        const asserts = file.is(at, "assert") or file.is(at, "assert_eq") or
            file.is(at, "assert_ne");
        if (asserts and file.is(at + 1, "!")) try lines.append(file.line_of(at));
    }
    if (lines.items.len == 0) return;
    try text.writer().print("        Assertions {{ file: \"src/{s}\", lines: &[", .{relative});
    for (lines.items, 0..) |line, index| {
        try text.writer().print("{s}{d}", .{ if (index == 0) "" else ", ", line });
    }
    try text.appendSlice("] },\n");
}

// =====================================================================
// A file's glue
// =====================================================================

const GlueOptions = struct {
    file: *const File,
    file_index: u16,
    relative: []const u8,
    module: []const u8,
    annotations: []const Annotation,
    registry: []const scanner.OperationEntry,
    targets: []const scanner.WorkerTarget,
    /// The table's entries, which each action of the file adds its own to.
    operations: *std.ArrayList(u8),
};

const Glue = struct {
    arena: std.mem.Allocator,
    options: GlueOptions,
    text: std.ArrayList(u8),
    /// The structs a reader and a writer were written for, and the rows.
    data_written: std.ArrayList([]const u8),
    rows_written: std.ArrayList([]const u8),

    fn print(glue: *Glue, comptime format: []const u8, arguments: anytype) !void {
        try glue.text.writer().print(format, arguments);
    }

    fn phase(glue: *const Glue, operation: []const u8, which: scanner.Phase) ?*const Annotation {
        for (glue.options.annotations) |*ann| {
            if (ann.phase != which or ann.file_index != glue.options.file_index) continue;
            if (std.mem.eql(u8, ann.operation, operation)) return ann;
        }
        return null;
    }

    /// What the build could not read, as the compiler says it.
    fn refuse(glue: *Glue, ann: *const Annotation, comptime why: []const u8) !void {
        try glue.print("compile_error!(\"src/{s}:{d}: [{s}] .{s}: " ++ why ++ "\");\n", .{
            glue.options.relative,
            ann.line,
            scanner.user_phase_name(ann.phase),
            ann.operation,
        });
    }

    fn written(list: *std.ArrayList([]const u8), name: []const u8) !bool {
        for (list.items) |found| if (std.mem.eql(u8, found, name)) return true;
        try list.append(name);
        return false;
    }

    /// How a field of a struct of data is read and written: as the SDK
    /// reads its type, or, for a struct of the file (alone, in an `Option`
    /// or in a `Vec`), by that struct's own reader.
    const Nested = struct { wrap: enum { none, option, vec }, name: []const u8 };

    fn nested(glue: *const Glue, field_type: Range) ?Nested {
        const file = glue.options.file;
        if (file.named(field_type)) |name| {
            if (file.struct_find(name) != null) return .{ .wrap = .none, .name = name };
        }
        if (file.wrapped(field_type, "Option")) |name| {
            if (file.struct_find(name) != null) return .{ .wrap = .option, .name = name };
        }
        if (file.wrapped(field_type, "Vec")) |name| {
            if (file.struct_find(name) != null) return .{ .wrap = .vec, .name = name };
        }
        return null;
    }

    /// The reader and the writer of a struct of data, and of the structs
    /// of the file its fields hold. False when it is not one the build
    /// reads.
    fn data_write(glue: *Glue, name: []const u8) !bool {
        const found = glue.options.file.struct_find(name) orelse return false;
        const fields = found.fields orelse return false;
        if (try written(&glue.data_written, name)) return true;
        for (fields) |field| {
            const inner = glue.nested(field.type) orelse continue;
            if (!try glue.data_write(inner.name)) return false;
        }

        try glue.print(
            "fn read_{s}(o: &mut glue::Object) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "    Ok(super::{s} {{\n",
            .{ name, name, name },
        );
        for (fields) |field| {
            const n = field.name;
            if (glue.nested(field.type)) |inner| switch (inner.wrap) {
                .none => try glue.print(
                    "        {s}: glue::field_with(o, \"{s}\", |v| glue::object(v, read_{s}))?,\n",
                    .{ n, n, inner.name },
                ),
                .option => try glue.print("        {s}: glue::field_option_with(o, \"{s}\", " ++
                    "|v| glue::object(v, read_{s}))?,\n", .{ n, n, inner.name }),
                .vec => try glue.print("        {s}: glue::field_with(o, \"{s}\", " ++
                    "|v| glue::vec(v, |v| glue::object(v, read_{s})))?,\n", .{ n, n, inner.name }),
            } else try glue.print("        {s}: glue::field(o, \"{s}\")?,\n", .{ n, n });
        }
        try glue.print("    }})\n}}\n" ++
            "fn write_{s}(d: &super::{s}, out: &mut glue::Out) {{\n", .{ name, name });
        for (fields) |field| {
            const n = field.name;
            const object = "glue::object_write(out, |out| write_";
            if (glue.nested(field.type)) |inner| switch (inner.wrap) {
                .none => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    object ++ "{s}(&d.{s}, out)));\n", .{ n, inner.name, n }),
                .option => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    "glue::option_write(out, &d.{s}, |item, out| " ++ object ++
                    "{s}(item, out))));\n", .{ n, n, inner.name }),
                .vec => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    "glue::vec_write(out, &d.{s}, |item, out| " ++ object ++
                    "{s}(item, out))));\n", .{ n, n, inner.name }),
            } else try glue.print("    glue::field_write(out, \"{s}\", &d.{s});\n", .{ n, n });
        }
        try glue.print("}}\n", .{});
        return true;
    }

    /// `impl Row` for a struct of the file a read gives. False when it is
    /// not one the build reads.
    fn row_write(glue: *Glue, name: []const u8) !bool {
        const found = glue.options.file.struct_find(name) orelse return false;
        const fields = found.fields orelse return false;
        if (try written(&glue.rows_written, name)) return true;
        try glue.print(
            "impl glue::Row for super::{s} {{\n" ++
                "    fn read(c: &mut glue::Cells) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "        Ok(super::{s} {{\n",
            .{ name, name, name },
        );
        for (fields) |field| {
            const n = field.name;
            try glue.print("            {s}: glue::cell(c, \"{s}\")?,\n", .{ n, n });
        }
        try glue.print("        }})\n    }}\n}}\n", .{});
        return true;
    }

    /// One action's glue, and its entry in the table.
    fn action_write(glue: *Glue, entry: scanner.OperationEntry) !void {
        const file = glue.options.file;
        const arena = glue.arena;
        const operation = entry.name;
        const handle = glue.phase(operation, .execute) orelse return;
        const options = glue.options;
        const kind = binding.operation_kind(options.annotations, options.targets, operation);
        if (kind != .request) {
            return glue.refuse(handle, "the build reads a request's action in Rust, and no " ++
                "worker, cron or action a worker names yet");
        }
        const route = glue.phase(operation, .translate);
        const prefetch = glue.phase(operation, .prefetch);
        const render = glue.phase(operation, .render);
        if (route == null or prefetch == null or render == null) {
            return glue.refuse(handle, "its route, prefetch, handle and render are read in " ++
                "one file");
        }
        for ([_]*const Annotation{ route.?, prefetch.?, handle, render.? }) |ann| {
            // Refused where it was bound: the build stops before this is compiled.
            if (ann.binding != .function) return;
        }

        const header = try rust.header_read(arena, file, handle.binding.function.header) orelse
            return glue.refuse(handle, "its declaration cannot be read");
        const types = if (header.parameters.len > 0)
            try rust.type_arguments(arena, file, header.parameters[0].type)
        else
            &[_]Range{};
        if (types.len != 2) return glue.refuse(handle, "its first parameter is " ++
            "`&HandleCtx<Data, Prefetched>`, which names the action's data and its " ++
            "prefetch's struct");
        const data = file.named(types[0]) orelse return glue.refuse(handle, "the data its " ++
            "context names is a struct of this file, or `NoData`");
        const prefetched = file.named(types[1]) orelse return glue.refuse(handle, "the " ++
            "prefetch's struct its context names is a struct of this file");
        const status = rust.status_enum(file, header) orelse return glue.refuse(handle, "it " ++
            "returns an enum of this file, its statuses");
        const variants = status.variants orelse return glue.refuse(handle, "a variant of " ++
            "its statuses' enum holds a value: a status is a name alone");

        const no_data = std.mem.eql(u8, data, "NoData") and file.struct_find(data) == null;
        if (!no_data and !try glue.data_write(data)) return glue.refuse(handle, "the data " ++
            "its context names is a struct of this file with named fields, or `NoData`");

        const reads = try rust.prefetch_reads(arena, file, prefetch.?) orelse
            return glue.refuse(prefetch.?, "a prefetch's body is the struct it returns, " ++
                "written out, each field one `db.query(..)` or `db.query_all(..)`");
        const keys = prefetch.?.prefetch_keys;
        const fields = file.struct_find(prefetched).?.fields.?;
        assert(fields.len == keys.len);
        for (fields) |field| {
            const row = file.wrapped(field.type, "Option") orelse file.wrapped(field.type, "Vec").?;
            if (!try glue.row_write(row)) return glue.refuse(prefetch.?, "a read gives rows " ++
                "of a struct of this file with named fields");
        }

        try glue.print(
            "fn {s}_rows(s: &mut glue::Sets) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "    Ok(super::{s} {{\n",
            .{ operation, prefetched, prefetched },
        );
        for (keys, 0..) |key, index| try glue.print("        {s}: glue::{s}(s, {d})?,\n", .{
            key.key, if (key.mode == .query) "one" else "many", index,
        });
        try glue.print("    }})\n}}\n" ++
            "fn {s}_status(s: &super::{s}) -> &'static str {{\n    match s {{\n", .{
            operation, status.name,
        });
        for (variants) |variant| try glue.print("        super::{s}::{s} => \"{s}\",\n", .{
            status.name, variant, try rust.status_name(arena, variant),
        });
        const data_type = if (no_data) "glue::NoData" else try std.fmt.allocPrint(
            arena,
            "super::{s}",
            .{data},
        );
        try glue.print("    }}\n}}\n" ++
            "static GLUE_{s}: glue::Glue<{s}, super::{s}, super::{s}> = glue::Glue {{\n" ++
            "    action: \"{s}\",\n", .{
            operation, data_type, prefetched, status.name, operation,
        });
        if (no_data) {
            try glue.print("    data_read: glue::no_data_read,\n" ++
                "    data_write: glue::no_data_write,\n", .{});
        } else {
            try glue.print("    data_read: read_{s},\n", .{data});
            try glue.print("    data_write: write_{s},\n", .{data});
        }
        try glue.print("    keys: &[\n", .{});
        for (keys, reads) |key, read| {
            const sql = read.sql orelse return glue.refuse(prefetch.?, "a read's SQL is one " ++
                "text written in its call");
            const parameters = read.parameters orelse return glue.refuse(prefetch.?, "a " ++
                "read's parameters are a `params![..]` written in its call");
            try glue.print("        glue::Key {{\n            name: \"{s}\",\n" ++
                "            mode: glue::QueryMode::{s},\n            sql: \"{}\",\n" ++
                "            parameters: {d},\n            line: {d},\n        }},\n", .{
                key.key,
                if (key.mode == .query) "Query" else "QueryAll",
                escaped(sql),
                parameters.len,
                file.line_of(read.call),
            });
        }
        try glue.print("    ],\n    rows: {s}_rows,\n    status: {s}_status,\n    statuses: &[", .{
            operation, operation,
        });
        for (variants, 0..) |variant, index| try glue.print("{s}\"{s}\"", .{
            if (index == 0) "" else ", ", try rust.status_name(arena, variant),
        });
        const live = route.?.live;
        try glue.print("],\n}};\n" ++
            "pub fn {s}(call: &mut glue::Call) {{\n" ++
            "    glue::{s}(call, &GLUE_{s}, super::{s}, super::{s}, super::{s}, super::{s})\n" ++
            "}}\n", .{
            operation,
            if (live) "live" else "request",
            operation,
            route.?.binding.function.name,
            prefetch.?.binding.function.name,
            handle.binding.function.name,
            render.?.binding.function.name,
        });

        const module = try std.mem.replaceOwned(u8, arena, glue.options.module, "/", "::");
        try glue.options.operations.writer().print(
            "            Operation {{ name: \"{s}\", value: {d}, kind: Kind::{s},\n" ++
                "                named: false,\n" ++
                "                run: crate::{s}::__sdk::{s} }},\n",
            .{ operation, entry.value, if (live) "Live" else "Request", module, operation },
        );
    }
};

fn glue_text(arena: std.mem.Allocator, options: GlueOptions) ![]const u8 {
    var glue: Glue = .{
        .arena = arena,
        .options = options,
        .text = std.ArrayList(u8).init(arena),
        .data_written = std.ArrayList([]const u8).init(arena),
        .rows_written = std.ArrayList([]const u8).init(arena),
    };
    try glue.print(
        "// Written by the build from src/{s}: do not edit.\n" ++
            "//\n" ++
            "// The glue of the file's actions: what the SDK needs of their types,\n" ++
            "// the reads the build found in each prefetch, and for each action a\n" ++
            "// function that hands its lifecycles to the SDK.\n" ++
            "#![allow(dead_code, non_snake_case, non_upper_case_globals, unused_variables)]\n" ++
            "\n" ++
            "#[allow(unused_imports)]\n" ++
            "use " ++ glue_path ++ " as glue;\n\n",
        .{options.relative},
    );
    for (options.registry) |entry| try glue.action_write(entry);
    return glue.text.items;
}

// =====================================================================
// The program
// =====================================================================

const MainOptions = struct {
    modules: []const []const u8,
    assertions: []const u8,
    operations: []const u8,
    annotations: []const Annotation,
    registry: []const scanner.OperationEntry,
    body_max: u32,
    fingerprint: u128,
    build_digest: u128,
};

const Route = struct { operation: []const u8, match: scanner.RouteMatch };

fn route_before(_: void, a: Route, b: Route) bool {
    const order = route_table.before(a.match.pattern, b.match.pattern);
    if (order != .eq) return order == .lt;
    return std.mem.order(u8, a.operation, b.operation) == .lt;
}

fn main_text(arena: std.mem.Allocator, options: MainOptions) ![]const u8 {
    var text = std.ArrayList(u8).init(arena);
    const w = text.writer();
    try w.writeAll("// Written by the build: do not edit.\n" ++
        "//\n" ++
        "// The project's Rust actions as one program: each file of the project\n" ++
        "// as a module, the table of its actions, and `main`, which serves a\n" ++
        "// running server or answers recorded CALLs.\n\n");
    try modules_write(arena, w, options.modules, "", 0);

    var routes = std.ArrayList(Route).init(arena);
    for (options.annotations) |ann| {
        if (ann.phase != .translate or !rust.rust_file(ann.file)) continue;
        const match = ann.route_match orelse continue;
        try routes.append(.{ .operation = ann.operation, .match = match });
    }
    // The order the server's own table has (`emit_routes_section`).
    std.mem.sort(Route, routes.items, {}, route_before);

    try w.writeAll("\n#[doc(hidden)]\nmod __sdk {\n" ++
        "    #[allow(unused_imports)]\n" ++
        "    use " ++ glue_path ++ "::{\n" ++
        "        Assertions, Kind, Operation, Route, Table, TableRoute, WorkerTable,\n" ++
        "    };\n" ++
        "    #[allow(unused_imports)]\n" ++
        "    use " ++ product.package ++ "::Method;\n\n" ++
        "    static ASSERTIONS: &[Assertions] = &[\n");
    try w.writeAll(options.assertions);
    try w.writeAll("    ];\n    pub static TABLE: Table = Table {\n        operations: &[\n");
    try w.writeAll(options.operations);
    try w.writeAll("        ],\n        routes: &[\n");
    for (routes.items) |route| {
        const method = @tagName(route.match.method);
        try w.print("            TableRoute {{ action: \"{s}\",\n" ++
            "                route: Route {{ method: Method::{c}{s}, pattern: \"{}\", query: &[", .{
            route.operation,
            std.ascii.toUpper(method[0]),
            method[1..],
            escaped(route.match.pattern),
        });
        for (route.match.query_params, 0..) |name, index| {
            try w.print("{s}\"{}\"", .{ if (index == 0) "" else ", ", escaped(name) });
        }
        try w.writeAll("] } },\n");
    }
    try w.print("        ],\n        body_max: {d},\n        assertions: ASSERTIONS,\n" ++
        "        dependencies: false,\n    }};\n" ++
        "    pub static WORKERS: WorkerTable = WorkerTable {{\n        workers: &[],\n" ++
        "        registry: &[\n", .{options.body_max});
    for (options.registry) |entry| {
        try w.print("            (\"{s}\", {d}),\n", .{ entry.name, entry.value });
    }
    try w.print("        ],\n        assertions: ASSERTIONS,\n    }};\n}}\n\n" ++
        "fn main() -> std::process::ExitCode {{\n" ++
        "    " ++ glue_path ++ "::main(&" ++ glue_path ++ "::Program {{\n" ++
        "        table: &__sdk::TABLE,\n        workers: &__sdk::WORKERS,\n" ++
        "        handlers_fingerprint: 0x{x:0>32},\n        build_digest: 0x{x:0>32},\n" ++
        "    }})\n}}\n", .{ options.fingerprint, options.build_digest });
    return text.items;
}

/// `pub mod name;` for each module under `prefix`, a folder's as a module
/// that holds its files'.
fn modules_write(
    arena: std.mem.Allocator,
    w: anytype,
    modules: []const []const u8,
    prefix: []const u8,
    depth: usize,
) !void {
    var folders = std.ArrayList([]const u8).init(arena);
    for (modules) |module| {
        if (!std.mem.startsWith(u8, module, prefix)) continue;
        const rest = module[prefix.len..];
        if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
            const folder = rest[0..slash];
            const seen = for (folders.items) |found| {
                if (std.mem.eql(u8, found, folder)) break true;
            } else false;
            if (seen) continue;
            try folders.append(folder);
            try w.writeByteNTimes(' ', depth * 4);
            try w.print("pub mod {s} {{\n", .{folder});
            const inner = try std.fmt.allocPrint(arena, "{s}{s}/", .{ prefix, folder });
            try modules_write(arena, w, modules, inner, depth + 1);
            try w.writeByteNTimes(' ', depth * 4);
            try w.writeAll("}\n");
        } else {
            try w.writeByteNTimes(' ', depth * 4);
            try w.print("pub mod {s};\n", .{rest});
        }
    }
}

/// A text as a Rust literal holds it, between its quotes.
fn escaped(text: []const u8) std.fmt.Formatter(escaped_format) {
    return .{ .data = text };
}

fn escaped_format(
    text: []const u8,
    comptime _: []const u8,
    _: std.fmt.FormatOptions,
    writer: anytype,
) !void {
    for (text) |char| switch (char) {
        '\\' => try writer.writeAll("\\\\"),
        '"' => try writer.writeAll("\\\""),
        '\n' => try writer.writeAll("\\n"),
        '\r' => try writer.writeAll("\\r"),
        '\t' => try writer.writeAll("\\t"),
        else => if (char < 0x20 or char == 0x7f) {
            try writer.print("\\u{{{x}}}", .{char});
        } else try writer.writeByte(char),
    };
}
