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
//!   and a function that hands the lifecycles to the SDK. A struct another
//!   file uses too, a row or data, has its reader in the glue of the file
//!   that declares it, which alone reaches its private fields: once,
//!   whoever uses it. Each name of the glue's own there has a capital
//!   letter, `rowsOf_order`, which no action's name can have
//!   (`snake_case_valid`, `annotation_scanner.zig`): the function of an
//!   action has its name;
//! - `src/main.rs`: the modules, the table of actions and of workers,
//!   `main`, and two modules of names, `worker` with a constant for each
//!   worker and `action` with one for each action a worker names
//!   (`annotation_rust_workers.zig`);
//! - `Cargo.toml`, which names the SDK as the folder `sdk` beside it: who
//!   runs the compiler puts it there.
//!
//! What the build cannot read of an action was refused before this is
//! written (`annotation_rust_reads.zig`). What the Rust compiler then
//! refuses of a type the glue uses, it says at a line of the glue: such a
//! line ends with the place in the developer's file it was written for
//! (`Mark`), which is what the developer is shown
//! (`compiler_said_rust.zig`).

const std = @import("std");
const assert = std.debug.assert;

const annotation_client = @import("annotation_client.zig");
const binding = @import("annotation_binding.zig");
const http = @import("dte/http.zig");
const product = @import("product.zig");
const rust = @import("annotation_rust.zig");
const rust_project = @import("annotation_rust_project.zig");
const rust_reads = @import("annotation_rust_reads.zig");
const route_table = @import("dte/route_table.zig");
const rust_workers = @import("annotation_rust_workers.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const File = rust.File;
const Type = rust_project.Type;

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
    var program: Program = .{
        .operations = std.ArrayList(u8).init(arena),
        .workers = std.ArrayList(u8).init(arena),
        .worker_names = std.ArrayList(u8).init(arena),
        .action_names = std.ArrayList(u8).init(arena),
    };
    const project = try rust_project.Project.read(arena, options.scan_dir, codes);
    const glues = try glues_write(arena, .{
        .project = &project,
        .annotations = annotations,
        .registry = registry,
        .targets = targets,
        .program = &program,
    }, options.scan_dir, codes);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for (codes, files[0..codes.len], glues, 0..) |code, source, *glue, index| {
        assert(std.mem.eql(u8, code.path, source.path));
        if (!rust.rust_file(code.path)) continue;
        const relative = glue.relative;
        const module = project.modules[index];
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

        try assertions_write(arena, &assertions, glue.file, relative);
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
            .data = glue.text.items,
        });
    }
    if (modules.items.len == 0) return;

    var digest: [32]u8 = undefined;
    hash.final(&digest);
    const fingerprint = @max(1, std.mem.readInt(u128, digest[0..16], .little));
    const main = try main_text(arena, .{
        .modules = modules.items,
        .assertions = assertions.items,
        .program = &program,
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
        if (!asserts or !file.is(at + 1, "!")) continue;
        // Each line once: two may stand on one.
        const line = file.line_of(at);
        if (lines.getLastOrNull() != line) try lines.append(line);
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
    project: *const rust_project.Project,
    annotations: []const Annotation,
    registry: []const scanner.OperationEntry,
    targets: []const scanner.WorkerTarget,
    program: *Program,
};

/// What `main.rs` has of every file: each action and each worker adds its
/// own as its glue is written.
const Program = struct {
    /// The table's operations.
    operations: std.ArrayList(u8),
    /// The workers' table's entries.
    workers: std.ArrayList(u8),
    /// What the module `worker` holds, and the module `action`.
    worker_names: std.ArrayList(u8),
    action_names: std.ArrayList(u8),
};

/// The place in the developer's file that a line of the glue is about, as
/// the line's last words: ` // src/orders.rs:12`.
const Mark = struct {
    relative: []const u8,
    line: u32,

    pub fn format(
        mark: Mark,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        assert(mark.line > 0);
        try writer.print(" // src/{s}:{d}", .{ mark.relative, mark.line });
    }
};

const Glue = struct {
    arena: std.mem.Allocator,
    options: GlueOptions,
    file: *const File,
    file_index: u16,
    /// The file's path in the folder of actions.
    relative: []const u8,
    /// The glue of every file, by the scan's index, this one's among them;
    /// undefined for a file of another language.
    all: []Glue,
    text: std.ArrayList(u8),
    /// The structs a reader and a writer were written for, and the rows.
    data_written: std.ArrayList([]const u8),
    rows_written: std.ArrayList([]const u8),

    fn print(glue: *Glue, comptime format: []const u8, arguments: anytype) !void {
        try glue.text.writer().print(format, arguments);
    }

    /// The place a line of the glue was written for: what its end says.
    fn mark(glue: *const Glue, line: u32) Mark {
        return .{ .relative = glue.relative, .line = line };
    }

    fn mark_of(glue: *const Glue, ann: *const Annotation) Mark {
        const file = glue.file;
        const header = file.range_of(ann.binding.function.header);
        return glue.mark(file.line_of(header.start));
    }

    fn written(list: *std.ArrayList([]const u8), name: []const u8) !bool {
        for (list.items) |found| if (std.mem.eql(u8, found, name)) return true;
        try list.append(name);
        return false;
    }

    /// The reader and the writer of a struct of data, and of the structs
    /// its fields hold: each in the glue of the file that declares it.
    fn data_write(user: *Glue, data: Type) !void {
        const glue = &user.all[data.file_index];
        const name = data.name;
        if (try written(&glue.data_written, name)) return;
        const file = glue.file;
        // All before this one's own text: one of them may be of this file.
        for (data.fields) |field| switch (try glue.nested(field)) {
            .type => |inner| try glue.data_write(inner.type),
            .none => {},
            .unread, .refused => unreachable,
        };

        try glue.print(
            "pub(crate) fn readOf_{s}(o: &mut glue::Object) -> " ++
                "Result<super::{s}, glue::ReadError> {{\n    Ok(super::{s} {{\n",
            .{ name, name, name },
        );
        for (data.fields) |field| {
            const n = field.name;
            const k = field.key();
            const place = glue.mark(file.line_of(field.type.start));
            const inner = switch (try glue.nested(field)) {
                .type => |inner| inner,
                .none => {
                    try glue.print("        {s}: glue::field(o, \"{s}\")?,{}\n", .{ n, k, place });
                    continue;
                },
                .unread, .refused => unreachable,
            };
            const reader = try glue.data_function(.read, inner.type);
            switch (inner.wrap) {
                .none => try glue.print("        {s}: glue::field_with(o, \"{s}\", " ++
                    "|v| glue::object(v, {s}))?,{}\n", .{ n, k, reader, place }),
                .option => try glue.print("        {s}: glue::field_option_with(o, \"{s}\", " ++
                    "|v| glue::object(v, {s}))?,{}\n", .{ n, k, reader, place }),
                .vec => try glue.print("        {s}: glue::field_with(o, \"{s}\", " ++
                    "|v| glue::vec(v, |v| glue::object(v, {s})))?,{}\n", .{ n, k, reader, place }),
            }
        }
        try glue.print("    }})\n}}\n" ++
            "pub(crate) fn writeOf_{s}(d: &super::{s}, out: &mut glue::Out) {{\n", .{ name, name });
        for (data.fields) |field| {
            const n = field.name;
            const k = field.key();
            const object = "glue::object_write(out, |out| ";
            const place = glue.mark(file.line_of(field.type.start));
            const inner = switch (try glue.nested(field)) {
                .type => |inner| inner,
                .none => {
                    try glue.print("    glue::field_write(out, \"{s}\", &d.{s});{}\n", .{
                        k, n, place,
                    });
                    continue;
                },
                .unread, .refused => unreachable,
            };
            const writer = try glue.data_function(.write, inner.type);
            switch (inner.wrap) {
                .none => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    object ++ "{s}(&d.{s}, out)));{}\n", .{ k, writer, n, place }),
                .option => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    "glue::option_write(out, &d.{s}, |item, out| " ++ object ++
                    "{s}(item, out))));{}\n", .{ k, n, writer, place }),
                .vec => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    "glue::vec_write(out, &d.{s}, |item, out| " ++ object ++
                    "{s}(item, out))));{}\n", .{ k, n, writer, place }),
            }
        }
        try glue.print("}}\n", .{});
    }

    fn nested(glue: *const Glue, field: rust.Field) !rust_reads.Nested {
        return rust_reads.nested(glue.options.project, glue.file_index, field.type);
    }

    /// The reader or the writer of a struct of data as this file's glue
    /// names it: another file's by its path. That the struct is the one the
    /// developer's code names here, the Rust compiler holds: its type is
    /// written as this file has it, `super::Name`.
    fn data_function(
        glue: *const Glue,
        comptime what: enum { read, write },
        data: Type,
    ) ![]const u8 {
        const owner = &glue.all[data.file_index];
        const name = (if (what == .read) "readOf" else "writeOf") ++ "_{s}";
        if (owner.file_index == glue.file_index) {
            return std.fmt.allocPrint(glue.arena, name, .{data.name});
        }
        return std.fmt.allocPrint(glue.arena, "crate::{s}::__sdk::" ++ name, .{
            try owner.module_path(), data.name,
        });
    }

    /// `impl Row` for a struct a read gives, in the glue of its file.
    fn row_write(user: *Glue, row: Type) !void {
        const glue = &user.all[row.file_index];
        const name = row.name;
        if (try written(&glue.rows_written, name)) return;
        const file = glue.file;
        try glue.print(
            "impl glue::Row for super::{s} {{\n" ++
                "    fn read(c: &mut glue::Cells) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "        Ok(super::{s} {{\n",
            .{ name, name, name },
        );
        for (row.fields) |field| {
            const n = field.name;
            try glue.print("            {s}: glue::cell(c, \"{s}\")?,{}\n", .{
                n, field.key(), glue.mark(file.line_of(field.type.start)),
            });
        }
        try glue.print("        }})\n    }}\n}}\n", .{});
    }

    /// The file as a path of modules of the program: `crate::orders::list`.
    fn module_path(glue: *const Glue) ![]const u8 {
        return std.mem.replaceOwned(
            u8,
            glue.arena,
            glue.options.project.modules[glue.file_index],
            "/",
            "::",
        );
    }

    /// The type of data named `data` as the glue writes it.
    fn data_type(glue: *const Glue, data: ?Type) ![]const u8 {
        const found = data orelse return "glue::NoData";
        return std.fmt.allocPrint(glue.arena, "super::{s}", .{found.name});
    }

    /// The constant a handle or a worker names `operation` by, and its
    /// place in the module of its kind.
    fn name_write(
        glue: *Glue,
        operation: []const u8,
        data: ?Type,
        comptime kind: enum { worker, action },
    ) !void {
        const constant = if (kind == .worker) "WORKER" else "ACTION";
        const sdk_type = if (kind == .worker) "Worker" else "Action";
        const writer = if (data) |found|
            try glue.data_function(.write, found)
        else
            "glue::no_data_write";
        try glue.print("pub const " ++ constant ++ "_{s}: " ++ product.package ++ "::" ++
            sdk_type ++ "<{s}> =\n    glue::" ++ @tagName(kind) ++ "_name(\"{s}\", {s});\n", .{
            operation, try glue.data_type(data), operation, writer,
        });
        const program = glue.options.program;
        const names = if (kind == .worker) &program.worker_names else &program.action_names;
        try names.writer().print(
            "    pub use crate::{s}::__sdk::" ++ constant ++ "_{s} as {s};\n",
            .{ try glue.module_path(), operation, operation },
        );
    }

    /// One worker's glue, and its entry in the workers' table.
    fn worker_write(glue: *Glue, read: rust_reads.Worker) !void {
        const worker = read.worker;
        const data = read.data;
        const function = worker.binding.function;
        if (data) |found| try glue.data_write(found);
        for (read.rows) |row| try glue.row_write(row);

        const operation = worker.operation;
        const timeout_ms = scanner.worker_timeout_ms(worker.*);
        const reader = if (data) |found|
            try glue.data_function(.read, found)
        else
            "glue::no_data_read";
        try glue.print(
            "static GLUE_{s}: glue::WorkerGlue<{s}> = glue::WorkerGlue {{\n" ++
                "    worker: \"{s}\",\n    timeout_ms: {d},\n    data_read: {s},\n}};\n" ++
                "pub fn {s}(call: &mut glue::Call) {{\n" ++
                "    glue::worker(call, &GLUE_{s}, super::{s}){}\n}}\n",
            .{
                operation,            try glue.data_type(data), operation, timeout_ms,
                reader,               operation,                operation, function.name,
                glue.mark_of(worker),
            },
        );
        try glue.name_write(operation, data, .worker);
        try glue.options.program.workers.writer().print(
            "            WorkerEntry {{ name: \"{s}\", run: crate::{s}::__sdk::{s} }},\n",
            .{ operation, try glue.module_path(), operation },
        );
    }

    /// Whether a worker names the action, and whether by its own code: a
    /// `// failed` names it for the server alone.
    fn named_by_workers(glue: *const Glue, operation: []const u8) struct { any: bool, code: bool } {
        var any = false;
        var code = false;
        for (glue.options.targets) |target| {
            if (!std.mem.eql(u8, target.operation, operation)) continue;
            any = true;
            if (!target.failure) code = true;
        }
        assert(any or !code);
        return .{ .any = any, .code = code };
    }

    /// What is written of an operation of the registry whose [worker] or
    /// [handle] is in this file.
    fn operation_write(glue: *Glue, entry: scanner.OperationEntry) !void {
        const options = glue.options;
        const scan: rust_reads.Scan = .{
            .annotations = options.annotations,
            .targets = options.targets,
        };
        for (options.annotations) |*ann| {
            if (ann.file_index != glue.file_index) continue;
            if (!std.mem.eql(u8, ann.operation, entry.name)) continue;
            switch (ann.phase) {
                .worker => switch (try rust_reads.worker_read(glue.arena, options.project, ann)) {
                    .read => |read| return glue.worker_write(read),
                    // The build stopped there (`rust_reads.check`).
                    .refused, .said => unreachable,
                },
                .execute => {
                    const found =
                        try rust_reads.action_read(glue.arena, options.project, scan, ann);
                    switch (found) {
                        .read => |read| return glue.action_write(entry, read),
                        .refused, .said => unreachable,
                    }
                },
                .translate, .prefetch, .render, .cron => {},
            }
        }
    }

    /// One action's glue, and its entry in the table.
    fn action_write(glue: *Glue, entry: scanner.OperationEntry, read: rust_reads.Action) !void {
        const file = glue.file;
        const arena = glue.arena;
        const operation = entry.name;
        const options = glue.options;
        const kind = read.kind;
        assert(kind != .worker);
        const route = read.route;
        const data = read.data;
        const prefetched = read.prefetched;
        const status = read.status;
        const variants = status.variants.?;
        const keys = read.prefetch.prefetch_keys;
        assert(read.rows.len == keys.len);
        assert(read.reads.len == keys.len);
        if (data) |found| try glue.data_write(found);
        for (read.rows) |row| try glue.row_write(row);

        try glue.print(
            "fn rowsOf_{s}(s: &mut glue::Sets) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "    Ok(super::{s} {{\n",
            .{ operation, prefetched, prefetched },
        );
        for (keys, 0..) |key, index| try glue.print("        {s}: glue::{s}(s, {d})?,\n", .{
            try rust.name_code(arena, key.key), if (key.mode == .query) "one" else "many", index,
        });
        try glue.print("    }})\n}}\n" ++
            "fn statusOf_{s}(s: &super::{s}) -> &'static str {{\n    match s {{\n", .{
            operation, status.name,
        });
        for (variants) |variant| try glue.print("        super::{s}::{s} => \"{s}\",\n", .{
            status.name, variant, try rust.status_name(arena, variant),
        });
        try glue.print("    }}\n}}\n" ++
            "static GLUE_{s}: glue::Glue<{s}, super::{s}, super::{s}> = glue::Glue {{\n" ++
            "    action: \"{s}\",\n", .{
            operation, try glue.data_type(data), prefetched, status.name, operation,
        });
        if (data) |found| {
            try glue.print("    data_read: {s},\n", .{try glue.data_function(.read, found)});
            try glue.print("    data_write: {s},\n", .{try glue.data_function(.write, found)});
        } else {
            try glue.print("    data_read: glue::no_data_read,\n" ++
                "    data_write: glue::no_data_write,\n", .{});
        }
        try glue.print("    keys: &[\n", .{});
        for (keys, read.reads) |key, key_read| {
            try glue.print("        glue::Key {{\n            name: \"{s}\",\n" ++
                "            mode: glue::QueryMode::{s},\n            sql: \"{}\",\n" ++
                "            parameters: {d},\n            line: {d},\n        }},\n", .{
                key.key,
                if (key.mode == .query) "Query" else "QueryAll",
                escaped(key_read.sql.?),
                key_read.parameters.?.len,
                file.line_of(key_read.call),
            });
        }
        try glue.print("    ],\n    rows: rowsOf_{s},\n    status: statusOf_{s},\n" ++
            "    statuses: &[", .{ operation, operation });
        for (variants, 0..) |variant, index| try glue.print("{s}\"{s}\"", .{
            if (index == 0) "" else ", ", try rust.status_name(arena, variant),
        });
        const live = if (route) |ann| ann.live else false;
        const run = switch (kind) {
            .request => if (live) "live" else "request",
            .cron, .submitted => "submitted",
            .worker => unreachable,
        };
        try glue.print("],\n}};\n" ++
            "pub fn {s}(call: &mut glue::Call) {{\n    glue::{s}(\n" ++
            "        call,\n        &GLUE_{s},\n", .{
            operation, run, operation,
        });
        // Each on its own line: what the compiler says of one is its own.
        for ([_]?*const Annotation{ route, read.prefetch, read.handle, read.render }) |found| {
            const ann = found orelse continue;
            try glue.print("        super::{s},{}\n", .{
                ann.binding.function.name, glue.mark_of(ann),
            });
        }
        try glue.print("    )\n}}\n", .{});

        const named = glue.named_by_workers(operation);
        if (named.code) try glue.name_write(operation, data, .action);
        try options.program.operations.writer().print(
            "            Operation {{ name: \"{s}\", value: {d}, kind: Kind::{s},\n" ++
                "                named: {},\n" ++
                "                run: crate::{s}::__sdk::{s} }},\n",
            .{
                operation, entry.value,
                switch (kind) {
                    .request => if (live) "Live" else "Request",
                    .cron => "Cron",
                    .submitted => "Submitted",
                    .worker => unreachable,
                },
                named.any, try glue.module_path(),
                operation,
            },
        );
    }
};

/// The glue of every file, by the scan's index. All are begun before any
/// is written: what one file's actions need of another's struct is written
/// in that one's.
fn glues_write(
    arena: std.mem.Allocator,
    options: GlueOptions,
    scan_dir: []const u8,
    codes: []const scanner.CodeRecord,
) ![]const Glue {
    const all = try arena.alloc(Glue, codes.len);
    for (codes, all, 0..) |code, *glue, index| {
        if (!rust.rust_file(code.path)) continue;
        glue.* = .{
            .arena = arena,
            .options = options,
            .file = options.project.file_at(@intCast(index)),
            .file_index = @intCast(index),
            .relative = rust_project.relative_path(scan_dir, code.path),
            .all = all,
            .text = std.ArrayList(u8).init(arena),
            .data_written = std.ArrayList([]const u8).init(arena),
            .rows_written = std.ArrayList([]const u8).init(arena),
        };
        try glue.print(
            "// Written by the build from src/{s}: do not edit.\n" ++
                "//\n" ++
                "// The glue of the file's actions: what the SDK needs of their types,\n" ++
                "// the reads the build found in each prefetch, and for each action and\n" ++
                "// worker a function that hands its lifecycles to the SDK. What another\n" ++
                "// file's actions need of this one's structs is here too.\n" ++
                "#![allow(dead_code, non_snake_case, non_upper_case_globals, " ++
                "unused_variables)]\n" ++
                "#![allow(private_interfaces)]\n" ++
                "\n" ++
                "#[allow(unused_imports)]\n" ++
                "use " ++ glue_path ++ " as glue;\n\n",
            .{glue.relative},
        );
    }
    for (codes, all) |code, *glue| {
        if (!rust.rust_file(code.path)) continue;
        for (options.registry) |entry| try glue.operation_write(entry);
    }
    return all;
}

// =====================================================================
// The program
// =====================================================================

const MainOptions = struct {
    modules: []const []const u8,
    assertions: []const u8,
    program: *const Program,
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
    try names_write(w, options.modules, rust_workers.worker_module, options.program.worker_names);
    try names_write(w, options.modules, rust_workers.action_module, options.program.action_names);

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
        "        Assertions, Kind, Operation, Route, Table, TableRoute, WorkerEntry, " ++
        "WorkerTable,\n" ++
        "    };\n" ++
        "    #[allow(unused_imports)]\n" ++
        "    use " ++ product.package ++ "::Method;\n\n" ++
        "    static ASSERTIONS: &[Assertions] = &[\n");
    try w.writeAll(options.assertions);
    try w.writeAll("    ];\n    pub static TABLE: Table = Table {\n        operations: &[\n");
    try w.writeAll(options.program.operations.items);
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
        "    pub static WORKERS: WorkerTable = WorkerTable {{\n        workers: &[\n{s}" ++
        "        ],\n        registry: &[\n", .{
        options.body_max, options.program.workers.items,
    });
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

/// The module `name` of the names handles and workers write. None for a
/// project that has none of them, which may then call a file so.
fn names_write(
    w: anytype,
    modules: []const []const u8,
    comptime name: []const u8,
    names: std.ArrayList(u8),
) !void {
    if (names.items.len == 0) return;
    for (modules) |module| {
        const first = module[0 .. std.mem.indexOfScalar(u8, module, '/') orelse module.len];
        // Refused by `rust_reads.check`.
        assert(!std.mem.eql(u8, first, name));
    }
    try w.print("\n#[allow(unused_imports)]\npub mod " ++ name ++ " {{\n{s}}}\n", .{names.items});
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

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// Each file's glue, for files of Rust that the build refuses nothing of.
fn test_glues(
    arena: std.mem.Allocator,
    codes: []const scanner.CodeRecord,
    registry: []const scanner.OperationEntry,
) ![]const Glue {
    const diagnostics = try arena.create(@import("build_diagnostic.zig").List);
    diagnostics.* = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    for (codes, 0..) |code, index| {
        const file_index: u16 = @intCast(index);
        const errors = try scanner.file_scan(
            arena,
            diagnostics,
            file_index,
            code.code,
            code.path,
            &annotations,
        );
        try testing.expectEqual(0, errors);
    }
    try rust.place(arena, diagnostics, annotations.items, codes);
    try rust_reads.check(arena, diagnostics, annotations.items, codes, &.{}, "src");
    try testing.expectEqual(0, diagnostics.errors_total);

    const program = try arena.create(Program);
    program.* = .{
        .operations = std.ArrayList(u8).init(arena),
        .workers = std.ArrayList(u8).init(arena),
        .worker_names = std.ArrayList(u8).init(arena),
        .action_names = std.ArrayList(u8).init(arena),
    };
    const project = try arena.create(rust_project.Project);
    project.* = try rust_project.Project.read(arena, "src", codes);
    return glues_write(arena, .{
        .project = project,
        .annotations = annotations.items,
        .registry = registry,
        .targets = &.{},
        .program = program,
    }, "src", codes);
}

const test_user =
    \\use crate::list::rows::{Order, Row};
    \\pub struct Prefetched { one: Option<Row> }
    \\pub enum Status { Ok }
    \\// [route] .NAME
    \\// match POST /NAME
    \\pub fn route(req: &Request) -> Option<Order> { None }
    \\// [prefetch] .NAME
    \\pub fn prefetch(ctx: &PrefetchCtx<Order>, db: &mut PrefetchDb) -> Prefetched {
    \\    Prefetched { one: db.query("SELECT id FROM o WHERE id = ?1", params![ctx.id]) }
    \\}
    \\// [handle] .NAME
    \\pub fn handle(ctx: &HandleCtx<Order, Prefetched>, db: &mut WriteDb) -> Status {
    \\    Status::Ok
    \\}
    \\// [render] .NAME
    \\pub fn render(ctx: &RenderCtx<Order, Prefetched, Status>, page: &mut Page) {}
    \\
;

test "glue: no name of its own is one an action can have" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    // Each after something the glue writes for `order`, or for its data.
    const names = [_][]const u8{
        "order",      "order_rows", "order_status", "rows_order",
        "glue_order", "read_order", "write_order",
    };
    const types_end = comptime std.mem.indexOf(u8, test_user, "// [route]").?;
    var code = std.ArrayList(u8).init(arena);
    // A struct may have a name in small letters: Rust warns, and compiles.
    try code.appendSlice("pub struct order { name: String }\nstruct Row { id: Id }\n" ++
        test_user["use crate::list::rows::{Order, Row};\n".len..types_end]);
    var registry: [names.len]scanner.OperationEntry = undefined;
    for (names, &registry, 1..) |name, *entry, value| {
        entry.* = .{ .name = name, .value = @intCast(value) };
        const action = try std.mem.replaceOwned(u8, arena, test_user[types_end..], "NAME", name);
        try code.appendSlice(try std.mem.replaceOwned(u8, arena, action, "Order", "order"));
    }
    const glues = try test_glues(
        arena,
        &.{.{ .path = "src/a.rs", .code = code.items }},
        &registry,
    );

    const text = glues[0].text.items;
    for (names) |name| {
        const function = try std.fmt.allocPrint(arena, "pub fn {s}(call: ", .{name});
        try testing.expectEqual(1, std.mem.count(u8, text, function));
    }
    // Every function and constant of the file, each of one name.
    var seen = std.StringHashMap(void).init(arena);
    var words = std.mem.tokenizeAny(u8, text, " \n(:<");
    while (words.next()) |word| {
        const declares = std.mem.eql(u8, word, "fn") or std.mem.eql(u8, word, "static");
        if (!declares) continue;
        const name = words.next().?;
        // The one of each `impl`.
        if (std.mem.eql(u8, name, "read")) continue;
        errdefer std.debug.print("{s}\n", .{name});
        try testing.expect(!(try seen.getOrPut(name)).found_existing);
    }
    try testing.expectEqual(names.len * 4 + 2, seen.count());
}

test "glue: an assertion's line is in the table once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const file = try rust.file_read(arena,
        \\fn f(a: u8) {
        \\    assert!(a > 1); assert!(a > 2); assert_eq!(a, 3);
        \\    assert_ne!(a, 4);
        \\}
        \\
    );
    var text = std.ArrayList(u8).init(arena);
    try assertions_write(arena, &text, &file, "a.rs");
    try testing.expectEqualStrings(
        "        Assertions { file: \"src/a.rs\", lines: &[2, 3] },\n",
        text.items,
    );
}

test "glue: a field named by a word of Rust is written as Rust takes it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var code: []const u8 = "pub struct Order { r#type: String, r#in: Option<Part> }\n" ++
        "pub struct Part { r#name: String }\nstruct Row { r#type: String }\n" ++
        test_user["use crate::list::rows::{Order, Row};\n".len..];
    code = try std.mem.replaceOwned(u8, arena, code, "one: ", "r#match: ");
    code = try std.mem.replaceOwned(u8, arena, code, "NAME", "ask");
    const glues = try test_glues(
        arena,
        &.{.{ .path = "src/a.rs", .code = code }},
        &.{.{ .name = "ask", .value = 1 }},
    );
    const text = glues[0].text.items;
    for ([_][]const u8{
        "r#type: glue::field(o, \"type\")?, ",
        "r#in: glue::field_option_with(o, \"in\", |v| ",
        "glue::field_write(out, \"type\", &d.r#type); ",
        "glue::field_write_with(out, \"in\", |out| glue::option_write(out, &d.r#in, ",
        " name: glue::field(o, \"name\")?, ",
        "r#type: glue::cell(c, \"type\")?, ",
        "r#match: glue::one(s, 0)?,\n",
        "            name: \"match\",\n",
    }) |line| {
        errdefer std.debug.print("{s}\n{s}\n", .{ line, text });
        try testing.expectEqual(1, std.mem.count(u8, text, line));
    }
}

test "glue: a struct that others use is read in its own file's glue, once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const user_a = try std.mem.replaceOwned(u8, arena, test_user, "NAME", "ask");
    const user_b = try std.mem.replaceOwned(u8, arena, test_user, "NAME", "buy");
    const glues = try test_glues(arena, &.{
        .{ .path = "src/a.rs", .code = user_a },
        .{ .path = "src/b.rs", .code = user_b },
        .{ .path = "src/list/rows.rs", .code = 
        \\use crate::parts::Part;
        \\pub struct Row { id: Id }
        \\pub struct Order {
        \\    name: String,
        \\    first: Part,
        \\    spare: Option<Part>,
        \\    parts: Vec<Part>,
        \\    before: Vec<Order>,
        \\}
        \\
        },
        .{ .path = "src/parts.rs", .code = "pub struct Part { pub cents: i64 }\n" },
    }, &.{ .{ .name = "ask", .value = 1 }, .{ .name = "buy", .value = 2 } });

    // The glue of its two users names it, and writes neither.
    for (glues[0..2]) |glue| {
        const text = glue.text.items;
        for ([_][]const u8{
            "    data_read: crate::list::rows::__sdk::readOf_Order,\n",
            "    data_write: crate::list::rows::__sdk::writeOf_Order,\n",
            "glue::Glue<super::Order, super::Prefetched, super::Status>",
        }) |line| try testing.expectEqual(1, std.mem.count(u8, text, line));
        for ([_][]const u8{ "fn readOf_", "fn writeOf_", "impl glue::Row" }) |written| {
            try testing.expectEqual(0, std.mem.count(u8, text, written));
        }
    }
    // Its own has each once, at its own lines, and names the third file's.
    for ([_][]const u8{
        "pub(crate) fn readOf_Order(o: &mut glue::Object) -> " ++
            "Result<super::Order, glue::ReadError> {\n",
        "pub(crate) fn writeOf_Order(d: &super::Order, out: &mut glue::Out) {\n",
        "impl glue::Row for super::Row {\n",
        "id: glue::cell(c, \"id\")?, // src/list/rows.rs:2\n",
        "        name: glue::field(o, \"name\")?, // src/list/rows.rs:4\n",
        "glue::object(v, crate::parts::__sdk::readOf_Part))?, // src/list/rows.rs:5\n",
        "glue::object(v, crate::parts::__sdk::readOf_Part))?, // src/list/rows.rs:6\n",
        "glue::object(v, crate::parts::__sdk::readOf_Part)))?, // src/list/rows.rs:7\n",
        "glue::object(v, readOf_Order)))?, // src/list/rows.rs:8\n",
        "crate::parts::__sdk::writeOf_Part(&d.first, out))); // src/list/rows.rs:5\n",
        "crate::parts::__sdk::writeOf_Part(item, out)))); // src/list/rows.rs:6\n",
        "crate::parts::__sdk::writeOf_Part(item, out)))); // src/list/rows.rs:7\n",
        "writeOf_Order(item, out)))); // src/list/rows.rs:8\n",
    }) |line| {
        errdefer std.debug.print("{s}\n{s}\n", .{ line, glues[2].text.items });
        try testing.expectEqual(1, std.mem.count(u8, glues[2].text.items, line));
    }
    const parts = glues[3].text.items;
    try testing.expectEqual(1, std.mem.count(u8, parts, "pub(crate) fn readOf_Part("));
    try testing.expectEqual(1, std.mem.count(u8, parts, "pub(crate) fn writeOf_Part("));
}
