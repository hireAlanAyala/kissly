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
const rust_reads = @import("annotation_rust_reads.zig");
const route_table = @import("dte/route_table.zig");
const rust_workers = @import("annotation_rust_workers.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const File = rust.File;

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
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for (codes, files[0..codes.len], 0..) |code, source, index| {
        assert(std.mem.eql(u8, code.path, source.path));
        if (!rust.rust_file(code.path)) continue;
        const relative = rust_reads.relative_path(options.scan_dir, code.path);
        const module = rust_reads.module_of(options.scan_dir, code.path);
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
            .program = &program,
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
    text: std.ArrayList(u8),
    /// The structs a reader and a writer were written for, and the rows.
    data_written: std.ArrayList([]const u8),
    rows_written: std.ArrayList([]const u8),

    fn print(glue: *Glue, comptime format: []const u8, arguments: anytype) !void {
        try glue.text.writer().print(format, arguments);
    }

    /// The place a line of the glue was written for: what its end says.
    fn mark(glue: *const Glue, line: u32) Mark {
        return .{ .relative = glue.options.relative, .line = line };
    }

    fn mark_of(glue: *const Glue, ann: *const Annotation) Mark {
        const file = glue.options.file;
        const header = file.range_of(ann.binding.function.header);
        return glue.mark(file.line_of(header.start));
    }

    fn written(list: *std.ArrayList([]const u8), name: []const u8) !bool {
        for (list.items) |found| if (std.mem.eql(u8, found, name)) return true;
        try list.append(name);
        return false;
    }

    /// The reader and the writer of a struct of data, and of the structs
    /// of the file its fields hold.
    fn data_write(glue: *Glue, name: []const u8) !void {
        if (try written(&glue.data_written, name)) return;
        const file = glue.options.file;
        const fields = file.struct_find(name).?.fields.?;
        for (fields) |field| {
            const inner = rust_reads.nested(file, field.type) orelse continue;
            try glue.data_write(inner.name);
        }

        try glue.print(
            "fn read_{s}(o: &mut glue::Object) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "    Ok(super::{s} {{\n",
            .{ name, name, name },
        );
        for (fields) |field| {
            const n = field.name;
            const place = glue.mark(file.line_of(field.type.start));
            if (rust_reads.nested(file, field.type)) |inner| switch (inner.wrap) {
                .none => try glue.print("        {s}: glue::field_with(o, \"{s}\", " ++
                    "|v| glue::object(v, read_{s}))?,{}\n", .{ n, n, inner.name, place }),
                .option => try glue.print("        {s}: glue::field_option_with(o, \"{s}\", " ++
                    "|v| glue::object(v, read_{s}))?,{}\n", .{ n, n, inner.name, place }),
                .vec => try glue.print("        {s}: glue::field_with(o, \"{s}\", " ++
                    "|v| glue::vec(v, |v| glue::object(v, read_{s})))?,{}\n", .{
                    n, n, inner.name, place,
                }),
            } else try glue.print("        {s}: glue::field(o, \"{s}\")?,{}\n", .{ n, n, place });
        }
        try glue.print("    }})\n}}\n" ++
            "fn write_{s}(d: &super::{s}, out: &mut glue::Out) {{\n", .{ name, name });
        for (fields) |field| {
            const n = field.name;
            const object = "glue::object_write(out, |out| write_";
            const place = glue.mark(file.line_of(field.type.start));
            if (rust_reads.nested(file, field.type)) |inner| switch (inner.wrap) {
                .none => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    object ++ "{s}(&d.{s}, out)));{}\n", .{ n, inner.name, n, place }),
                .option => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    "glue::option_write(out, &d.{s}, |item, out| " ++ object ++
                    "{s}(item, out))));{}\n", .{ n, n, inner.name, place }),
                .vec => try glue.print("    glue::field_write_with(out, \"{s}\", |out| " ++
                    "glue::vec_write(out, &d.{s}, |item, out| " ++ object ++
                    "{s}(item, out))));{}\n", .{ n, n, inner.name, place }),
            } else try glue.print("    glue::field_write(out, \"{s}\", &d.{s});{}\n", .{
                n, n, place,
            });
        }
        try glue.print("}}\n", .{});
    }

    /// `impl Row` for a struct of the file a read gives.
    fn row_write(glue: *Glue, name: []const u8) !void {
        if (try written(&glue.rows_written, name)) return;
        const file = glue.options.file;
        try glue.print(
            "impl glue::Row for super::{s} {{\n" ++
                "    fn read(c: &mut glue::Cells) -> Result<super::{s}, glue::ReadError> {{\n" ++
                "        Ok(super::{s} {{\n",
            .{ name, name, name },
        );
        for (file.struct_find(name).?.fields.?) |field| {
            const n = field.name;
            try glue.print("            {s}: glue::cell(c, \"{s}\")?,{}\n", .{
                n, n, glue.mark(file.line_of(field.type.start)),
            });
        }
        try glue.print("        }})\n    }}\n}}\n", .{});
    }

    /// The file as a path of modules of the program: `crate::orders::list`.
    fn module_path(glue: *const Glue) ![]const u8 {
        return std.mem.replaceOwned(u8, glue.arena, glue.options.module, "/", "::");
    }

    /// The type of data named `data` as the glue writes it.
    fn data_type(glue: *const Glue, data: ?[]const u8) ![]const u8 {
        const name = data orelse return "glue::NoData";
        return std.fmt.allocPrint(glue.arena, "super::{s}", .{name});
    }

    /// The constant a handle or a worker names `operation` by, and its
    /// place in the module of its kind.
    fn name_write(
        glue: *Glue,
        operation: []const u8,
        data: ?[]const u8,
        comptime kind: enum { worker, action },
    ) !void {
        const constant = if (kind == .worker) "WORKER" else "ACTION";
        const sdk_type = if (kind == .worker) "Worker" else "Action";
        const writer = if (data) |name|
            try std.fmt.allocPrint(glue.arena, "write_{s}", .{name})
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
        const arena = glue.arena;
        const worker = read.worker;
        const data = read.data;
        const function = worker.binding.function;
        if (data) |name| try glue.data_write(name);
        for (read.rows) |row| try glue.row_write(row);

        const operation = worker.operation;
        const timeout_ms = scanner.worker_timeout_ms(worker.*);
        const reader = if (data) |name|
            try std.fmt.allocPrint(arena, "read_{s}", .{name})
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
            if (ann.file_index != options.file_index) continue;
            if (!std.mem.eql(u8, ann.operation, entry.name)) continue;
            switch (ann.phase) {
                .worker => switch (try rust_reads.worker_read(glue.arena, options.file, ann)) {
                    .read => |read| return glue.worker_write(read),
                    // The build stopped there (`rust_reads.check`).
                    .refused, .said => unreachable,
                },
                .execute => {
                    const found = try rust_reads.action_read(glue.arena, options.file, scan, ann);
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
        const file = glue.options.file;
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
        const fields = file.struct_find(prefetched).?.fields.?;
        assert(fields.len == keys.len);
        assert(read.reads.len == keys.len);
        if (data) |name| try glue.data_write(name);
        for (fields) |field| {
            const row = file.wrapped(field.type, "Option") orelse file.wrapped(field.type, "Vec").?;
            try glue.row_write(row);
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
        try glue.print("    }}\n}}\n" ++
            "static GLUE_{s}: glue::Glue<{s}, super::{s}, super::{s}> = glue::Glue {{\n" ++
            "    action: \"{s}\",\n", .{
            operation, try glue.data_type(data), prefetched, status.name, operation,
        });
        if (data) |name| {
            try glue.print("    data_read: read_{s},\n", .{name});
            try glue.print("    data_write: write_{s},\n", .{name});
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
        try glue.print("    ],\n    rows: {s}_rows,\n    status: {s}_status,\n    statuses: &[", .{
            operation, operation,
        });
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
            "// the reads the build found in each prefetch, and for each action and\n" ++
            "// worker a function that hands its lifecycles to the SDK.\n" ++
            "#![allow(dead_code, non_snake_case, non_upper_case_globals, unused_variables)]\n" ++
            "#![allow(private_interfaces)]\n" ++
            "\n" ++
            "#[allow(unused_imports)]\n" ++
            "use " ++ glue_path ++ " as glue;\n\n",
        .{options.relative},
    );
    for (options.registry) |entry| try glue.operation_write(entry);
    return glue.text.items;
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
