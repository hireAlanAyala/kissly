//! An action or a worker in Rust as the glue is written from it: the types
//! its lifecycles name, and the reads of its prefetch. A row or the data
//! may be a struct of another file (`annotation_rust_project.zig`).
//!
//! The glue (`annotation_rust_glue.zig`) is code the developer never sees,
//! so nothing may be wrong in it that they have to mend. What the build
//! cannot read is refused here, at the developer's line, before any glue is
//! written: `check` says it in the scan, and the glue reads the same files
//! by the same functions, which then refuse nothing.
//!
//! The first thing wrong with an action is the one that is said.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const binding = @import("annotation_binding.zig");
const diagnostic = @import("build_diagnostic.zig");
const product = @import("product.zig");
const rust = @import("annotation_rust.zig");
const rust_project = @import("annotation_rust_project.zig");
const scanner = @import("annotation_scanner.zig");
const words = @import("build_diagnostic_rust.zig");
const workers = @import("annotation_rust_workers.zig");

const Annotation = scanner.Annotation;
const File = rust.File;
const Kind = diagnostic.Kind;
const Project = rust_project.Project;
const Range = rust.Range;
const Span = diagnostic.Span;
const Type = rust_project.Type;
const Error = error{OutOfMemory};

/// An action the glue is written for.
pub const Action = struct {
    kind: binding.OperationKind,
    route: ?*const Annotation,
    prefetch: *const Annotation,
    handle: *const Annotation,
    render: ?*const Annotation,
    /// The struct of its data; null for `NoData`.
    data: ?Type,
    /// The struct its prefetch returns, and its reads in the order of the
    /// prefetch's keys, each with its SQL and its parameters.
    prefetched: []const u8,
    reads: []const rust.Read,
    /// The structs of its rows, one for each read.
    rows: []const Type,
    /// The enum of its statuses, whose variants are names alone.
    status: *const rust.Enum,
};

pub const Worker = struct {
    worker: *const Annotation,
    /// The struct of its data; null for `NoData`.
    data: ?Type,
    /// The structs of the rows its reads give.
    rows: []const Type,
};

pub fn FoundType(comptime Read: type) type {
    return union(enum) {
        read: Read,
        refused: diagnostic.Diagnostic,
        /// Another check has said it: the action has no glue, and the build
        /// stops before any is written.
        said,
    };
}

pub const Scan = struct {
    annotations: []const Annotation,
    targets: []const scanner.WorkerTarget,
};

fn refusal(kind: Kind, ann: *const Annotation, span: Span, name: []const u8) diagnostic.Diagnostic {
    return diagnostic.make(kind, ann.file_index, span, .{ .annotation = ann.span, .name = name });
}

fn related(
    kind: Kind,
    ann: *const Annotation,
    span: Span,
    other: *const Annotation,
) diagnostic.Diagnostic {
    return diagnostic.make(kind, ann.file_index, span, .{
        .annotation = ann.span,
        .related = scanner.annotation_place(other.*),
    });
}

/// What the developer is told of a struct named as the build does not
/// follow: at the place that is written, which for a field of a struct of
/// another file is in that one.
fn named_wrong(ann: *const Annotation, wrong: rust_project.Refused) diagnostic.Diagnostic {
    return diagnostic.make(wrong.kind, wrong.file_index, wrong.span, .{
        .annotation = if (wrong.file_index == ann.file_index) ann.span else null,
        .name = wrong.name,
        .related = if (wrong.read_at) |span|
            .{ .file = wrong.file_index, .span = span }
        else
            null,
    });
}

fn lifecycle(scan: Scan, operation: []const u8, phase: scanner.Phase) ?*const Annotation {
    for (scan.annotations) |*ann| {
        if (ann.phase == phase and std.mem.eql(u8, ann.operation, operation)) return ann;
    }
    return null;
}

/// The data a context names: the struct, or null for `NoData`.
fn data_read(
    arena: std.mem.Allocator,
    project: *const Project,
    ann: *const Annotation,
    context: Range,
) Error!FoundType(?Type) {
    const found: Type = switch (try project.find(ann.file_index, context)) {
        .type => |found| found,
        .refused => |wrong| return .{ .refused = named_wrong(ann, wrong) },
        .none, .unread => {
            const file = project.file_at(ann.file_index);
            const name = file.named(context) orelse "";
            if (std.mem.eql(u8, name, "NoData") and file.struct_find(name) == null) {
                return .{ .read = null };
            }
            return .{
                .refused = refusal(.rust_data_unread, ann, file.span_of(context), ""),
            };
        },
    };
    var seen = std.ArrayList(Type).init(arena);
    try seen.append(found);
    var at: usize = 0;
    // Each struct once: one may hold a list of itself.
    while (at < seen.items.len) : (at += 1) {
        const holder = seen.items[at];
        for (holder.fields) |field| switch (try nested(project, holder.file_index, field.type)) {
            .none => {},
            .refused => |wrong| return .{ .refused = named_wrong(ann, wrong) },
            .unread => {
                const span = project.file_at(holder.file_index).span_of(field.type);
                return .{ .refused = diagnostic.make(.rust_data_unread, holder.file_index, span, .{
                    .annotation = if (holder.file_index == ann.file_index) ann.span else null,
                }) };
            },
            .type => |inner| for (seen.items) |known| {
                if (known.same(inner.type)) break;
            } else try seen.append(inner.type),
        };
    }
    return .{ .read = found };
}

/// How a field of a struct of data is read and written: as the SDK reads
/// its type (`none`), or, for a struct of the project's (alone, in an
/// `Option` or in a `Vec`), by that struct's own reader.
pub const Nested = union(enum) {
    none,
    type: struct { wrap: enum { none, option, vec }, type: Type },
    unread,
    refused: rust_project.Refused,
};

/// Of a field's type as it is written in the file `file_index`.
pub fn nested(project: *const Project, file_index: u16, field_type: Range) Error!Nested {
    const file = project.file_at(file_index);
    const option = file.inner_of(field_type, "Option");
    const vec = file.inner_of(field_type, "Vec");
    return switch (try project.find(file_index, option orelse vec orelse field_type)) {
        .none => .none,
        .unread => .unread,
        .refused => |wrong| .{ .refused = wrong },
        .type => |found| .{ .type = .{
            .wrap = if (option != null) .option else if (vec != null) .vec else .none,
            .type = found,
        } },
    };
}

/// The struct rows are read into, named at `name`; what is wrong with one
/// that is none is said at `whole`.
fn row_read(
    project: *const Project,
    ann: *const Annotation,
    name: Range,
    whole: Range,
) Error!FoundType(Type) {
    return switch (try project.find(ann.file_index, name)) {
        .type => |found| .{ .read = found },
        .refused => |wrong| .{ .refused = named_wrong(ann, wrong) },
        .none, .unread => .{ .refused = refusal(
            .rust_row_unread,
            ann,
            project.file_at(ann.file_index).span_of(whole),
            "",
        ) },
    };
}

/// Where a function's first parameter is, or its declaration for none.
fn parameter_span(file: *const File, ann: *const Annotation, header: ?rust.Header) Span {
    if (header) |read| {
        if (read.parameters.len > 0) return file.span_of(read.parameters[0].type);
    }
    return ann.binding.function.header;
}

pub fn worker_read(
    arena: std.mem.Allocator,
    project: *const Project,
    worker: *const Annotation,
) Error!FoundType(Worker) {
    assert(worker.phase == .worker);
    if (worker.binding != .function) return .said;
    const file = project.file_at(worker.file_index);
    const header = try rust.header_read(arena, file, worker.binding.function.header);
    const types = if (header != null and header.?.parameters.len == 2)
        try rust.type_arguments(arena, file, header.?.parameters[0].type)
    else
        &[_]Range{};
    if (types.len != 1) return .{ .refused = refusal(
        .rust_context_unread,
        worker,
        parameter_span(file, worker, header),
        words.context_worker,
    ) };
    const data = switch (try data_read(arena, project, worker, types[0])) {
        .read => |data| data,
        .refused => |refused| return .{ .refused = refused },
        .said => unreachable,
    };
    var rows = std.ArrayList(Type).init(arena);
    for (try workers.reads_of(arena, file, worker)) |read| {
        const row = if (read.row) |row| (if (row.len() > 0) row else null) else null;
        if (row == null) {
            const call = file.span_of(.{ .start = read.call, .end = read.call + 1 });
            return .{ .refused = refusal(.rust_row_unread, worker, call, "") };
        }
        switch (try row_read(project, worker, row.?, row.?)) {
            .read => |found| try rows.append(found),
            .refused => |refused| return .{ .refused = refused },
            .said => unreachable,
        }
    }
    return .{ .read = .{ .worker = worker, .data = data, .rows = rows.items } };
}

pub fn action_read(
    arena: std.mem.Allocator,
    project: *const Project,
    scan: Scan,
    handle: *const Annotation,
) Error!FoundType(Action) {
    assert(handle.phase == .execute);
    const operation = handle.operation;
    const kind = binding.operation_kind(scan.annotations, scan.targets, operation);
    // A worker with a [handle] is refused for it.
    if (kind == .worker) return .said;
    const route = lifecycle(scan, operation, .translate);
    const render = lifecycle(scan, operation, .render);
    // One that is missing, or has no function, was said where it is missing.
    const prefetch = lifecycle(scan, operation, .prefetch) orelse return .said;
    if (kind == .request and (route == null or render == null)) return .said;
    for ([_]?*const Annotation{ route, prefetch, handle, render }) |found| {
        const ann = found orelse continue;
        if (ann.binding != .function) return .said;
        if (ann.file_index == handle.file_index) continue;
        return .{ .refused = related(.rust_lifecycles_apart, ann, ann.span, handle) };
    }

    const file = project.file_at(handle.file_index);
    const header = try rust.header_read(arena, file, handle.binding.function.header);
    const types = if (header != null and header.?.parameters.len > 0)
        try rust.type_arguments(arena, file, header.?.parameters[0].type)
    else
        &[_]Range{};
    if (types.len != 2) return .{ .refused = refusal(
        .rust_context_unread,
        handle,
        parameter_span(file, handle, header),
        if (kind == .cron)
            words.context_cron
        else if (route != null and route.?.live)
            words.context_live
        else
            words.context_handle,
    ) };

    const data = switch (try data_read(arena, project, handle, types[0])) {
        .read => |data| data,
        .refused => |refused| return .{ .refused = refused },
        .said => unreachable,
    };
    if (kind == .cron and data != null) return .{
        .refused = refusal(.rust_cron_data, handle, file.span_of(types[0]), ""),
    };

    const prefetched = switch (try prefetched_read(arena, project, prefetch)) {
        .read => |read| read,
        .refused => |refused| return .{ .refused = refused },
        .said => return .said,
    };
    const named = file.named(types[1]) orelse "";
    if (!std.mem.eql(u8, named, prefetched.name)) return .{
        .refused = related(.rust_prefetched_other, handle, file.span_of(types[1]), prefetch),
    };

    const status = rust.status_enum(file, header.?);
    if (status == null or status.?.variants == null or status.?.variants.?.len == 0) return .{
        .refused = refusal(
            .rust_status_unread,
            handle,
            if (header.?.returned.len() > 0)
                file.span_of(header.?.returned)
            else
                handle.binding.function.header,
            "",
        ),
    };
    return .{ .read = .{
        .kind = kind,
        .route = route,
        .prefetch = prefetch,
        .handle = handle,
        .render = render,
        .data = data,
        .prefetched = prefetched.name,
        .reads = prefetched.reads,
        .rows = prefetched.rows,
        .status = status.?,
    } };
}

const Prefetched = struct {
    name: []const u8,
    reads: []const rust.Read,
    rows: []const Type,
};

/// The struct a prefetch returns and its reads. `annotation_rust.place`
/// has read its fields as the names of its reads, and refused those that
/// are none.
fn prefetched_read(
    arena: std.mem.Allocator,
    project: *const Project,
    prefetch: *const Annotation,
) Error!FoundType(Prefetched) {
    const file = project.file_at(prefetch.file_index);
    const function = prefetch.binding.function;
    const header = try rust.header_read(arena, file, function.header) orelse return .said;
    const name = file.named(header.returned) orelse return .said;
    const found = file.struct_find(name) orelse return .said;
    const fields = found.fields orelse return .said;
    if (fields.len != prefetch.prefetch_keys.len) return .said;

    const reads = try rust.prefetch_reads(arena, file, prefetch) orelse return .{
        .refused = refusal(.rust_prefetch_body, prefetch, body_last(file, prefetch), ""),
    };
    assert(reads.len == fields.len);
    const rows = try arena.alloc(Type, fields.len);
    for (prefetch.prefetch_keys, reads, rows) |key, read, *row| {
        // The keys are this struct's fields, in the order the reads run in.
        const field = for (fields) |field| {
            if (std.mem.eql(u8, field.key(), key.key)) break field;
        } else unreachable;
        const named = file.inner_of(field.type, "Option") orelse file.inner_of(field.type, "Vec").?;
        row.* = switch (try row_read(project, prefetch, named, field.type)) {
            .read => |read_into| read_into,
            .refused => |refused| return .{ .refused = refused },
            .said => unreachable,
        };
        if (read.sql == null) return .{
            .refused = refusal(.sql_not_literal, prefetch, file.span_of(read.arguments[0]), ""),
        };
        if (read.parameters == null) return .{ .refused = refusal(
            .rust_parameters_unread,
            prefetch,
            file.span_of(read.arguments[1]),
            "",
        ) };
    }
    return .{ .read = .{ .name = name, .reads = reads, .rows = rows } };
}

/// What a prefetch's body ends with, which is to be its struct: from after
/// the last `;` or block of the body itself.
fn body_last(file: *const File, prefetch: *const Annotation) Span {
    const body = rust.body_range(file, prefetch.binding.function.body);
    if (body.len() == 0) return prefetch.binding.function.header;
    var last: Range = .{ .start = body.start, .end = body.start };
    var at = body.start;
    while (at < body.end) {
        const start = at;
        const opens = file.is(at, "{") or file.is(at, "(") or file.is(at, "[");
        at = if (opens) file.close_of(at, body) else at + 1;
        if (!file.is(start, ";")) continue;
        if (at < body.end) last.start = at;
    }
    last.end = body.end;
    return file.span_of(last);
}

// =====================================================================
// Names
// =====================================================================

fn module_word(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |char| {
        const good = std.ascii.isLower(char) or std.ascii.isDigit(char) or char == '_';
        if (!good) return false;
    }
    return !std.mem.eql(u8, name, "_") and !rust.keyword(name);
}

/// What the glue's own module in each file is called.
const glue_module = "__sdk";

/// The part of a file's path, from the folder of actions, that names no
/// module of the program; null when each does. `others` are the modules of
/// every file.
fn module_wrong(
    scan: Scan,
    module: []const u8,
    others: []const []const u8,
) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, module, '/');
    while (parts.next()) |part| {
        if (!module_word(part) or std.mem.eql(u8, part, glue_module)) return part;
    }
    const top = module[0 .. std.mem.indexOfScalar(u8, module, '/') orelse module.len];
    for ([_][]const u8{ "main", "std", "core", "alloc", product.package }) |taken| {
        if (std.mem.eql(u8, top, taken)) return top;
    }
    // The two modules of names are there when they hold any.
    if (std.mem.eql(u8, top, workers.worker_module)) {
        for (scan.annotations) |ann| if (ann.phase == .worker) return top;
    }
    if (std.mem.eql(u8, top, workers.action_module)) {
        for (scan.targets) |target| if (!target.failure) return top;
    }
    // A folder of the same name is a module too.
    for (others) |other| {
        if (other.len > module.len and other[module.len] == '/' and
            std.mem.startsWith(u8, other, module)) return std.fs.path.basename(module);
    }
    return null;
}

fn names_check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    scan: Scan,
    scan_dir: []const u8,
    files: []const scanner.CodeRecord,
) Error!void {
    var modules = std.ArrayList([]const u8).init(arena);
    for (files) |file| {
        if (!rust.rust_file(file.path)) continue;
        try modules.append(rust_project.module_of(scan_dir, file.path));
    }
    for (files, 0..) |file, index| {
        if (!rust.rust_file(file.path)) continue;
        const module = rust_project.module_of(scan_dir, file.path);
        const wrong = module_wrong(scan, module, modules.items) orelse continue;
        const line = std.mem.indexOfScalar(u8, file.code, '\n') orelse file.code.len;
        diagnostics.add(diagnostic.make(.rust_file_name, @intCast(index), .{
            .start = 0,
            .end = @intCast(line),
        }, .{ .annotation = null, .name = wrong }));
    }
    for (scan.annotations) |ann| {
        if (!rust.rust_file(ann.file) or !rust.keyword(ann.operation)) continue;
        diagnostics.add(
            scanner.annotation_diagnostic(.action_name_reserved, ann, ann.operation),
        );
    }
}

// =====================================================================
// The check
// =====================================================================

/// Everything of the project's Rust that the glue could not be written
/// from, at its line.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    files: []const scanner.CodeRecord,
    targets: []const scanner.WorkerTarget,
    scan_dir: []const u8,
) Error!void {
    const scan: Scan = .{ .annotations = annotations, .targets = targets };
    try names_check(arena, diagnostics, scan, scan_dir, files);
    const project = try Project.read(arena, scan_dir, files);
    for (annotations) |*ann| {
        if (!rust.rust_file(ann.file)) continue;
        if (ann.phase != .worker and ann.phase != .execute) continue;
        if (ann.phase == .worker) switch (try worker_read(arena, &project, ann)) {
            .refused => |refused| add_once(diagnostics, refused),
            .read, .said => {},
        } else switch (try action_read(arena, &project, scan, ann)) {
            .refused => |refused| add_once(diagnostics, refused),
            .read, .said => {},
        }
    }
}

/// One `use`, or one struct of data, serves many actions: what is wrong
/// with it is said once.
fn add_once(diagnostics: *diagnostic.List, refused: diagnostic.Diagnostic) void {
    for (diagnostics.errors_slice()) |known| {
        if (known.kind == refused.kind and known.file == refused.file and
            known.span.start == refused.span.start) return;
    }
    diagnostics.add(refused);
}

// =====================================================================
// Tests
// =====================================================================

/// A file of one action, in parts a test puts others in the place of.
const test_parts = struct {
    types: []const u8 =
        \\pub struct NewOrder { name: String }
        \\struct Row { id: Id }
        \\pub struct Prefetched { order: Option<Row>, all: Vec<Row> }
        \\pub enum Status { Ok, SoldOut }
        \\
    ,
    first: []const u8 =
        \\// [route] .order
        \\// match POST /orders
        \\pub fn route(req: &Request) -> Option<NewOrder> { None }
        \\
    ,
    prefetch: []const u8 =
        \\pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) -> Prefetched {
        \\    Prefetched {
        \\        order: db.query("SELECT id FROM o WHERE id = ?1", params![ctx.id]),
        \\        all: db.query_all("SELECT id FROM o LIMIT 9", params![]),
        \\    }
        \\}
        \\
    ,
    handle: []const u8 =
        \\pub fn handle(ctx: &HandleCtx<NewOrder, Prefetched>, db: &mut WriteDb) -> Status {
        \\    Status::Ok
        \\}
        \\
    ,
    last: []const u8 =
        \\// [render] .order
        \\pub fn render(ctx: &RenderCtx<NewOrder, Prefetched, Status>, page: &mut Page) {}
        \\
    ,

    fn text(parts: test_parts, arena: std.mem.Allocator) ![]const u8 {
        return std.mem.concat(arena, u8, &.{
            parts.types,            parts.first,  "// [prefetch] .order\n", parts.prefetch,
            "// [handle] .order\n", parts.handle, parts.last,
        });
    }
};

/// What the check says of files: each kind, and the text it points at.
fn test_said(
    arena: std.mem.Allocator,
    paths: []const []const u8,
    sources: []const []const u8,
) ![]const []const u8 {
    const diagnostics = try arena.create(diagnostic.List);
    diagnostics.* = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    const files = try arena.alloc(scanner.CodeRecord, sources.len);
    for (files, paths, sources, 0..) |*file, path, source, index| {
        file.* = .{ .path = path, .code = source };
        const errors =
            try scanner.file_scan(arena, diagnostics, @intCast(index), source, path, &annotations);
        try testing.expectEqual(0, errors);
    }
    try rust.place(arena, diagnostics, annotations.items, files);
    try check(arena, diagnostics, annotations.items, files, &.{}, "src");
    const said = try arena.alloc([]const u8, diagnostics.errors_count);
    for (said, diagnostics.errors_slice()) |*text, found| {
        text.* = try std.fmt.allocPrint(arena, "{s}: {s}", .{
            @tagName(found.kind), found.span.text(sources[found.file]),
        });
    }
    return said;
}

test "reads: each thing the glue cannot be written from is said at its own text" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const good = test_parts{};
    for ([_]struct { parts: test_parts, said: ?[]const u8 }{
        .{ .parts = .{}, .said = null },
        .{ .parts = .{
            .handle = "pub fn handle(ctx: &Ctx, db: &mut WriteDb) -> Status { Status::Ok }\n",
        }, .said = "rust_context_unread: &Ctx" },
        .{ .parts = .{
            .handle = "pub fn handle() -> Status { Status::Ok }\n",
        }, .said = "rust_context_unread: pub fn handle() -> Status " },
        .{ .parts = .{
            .handle = "pub fn handle(ctx: &HandleCtx<Vec<i64>, Prefetched>) -> Status { a }\n",
        }, .said = "rust_data_unread: Vec<i64>" },
        .{ .parts = .{
            .types = "pub struct NewOrder { total: Option<Cents> }\npub struct Cents(i64);\n" ++
                good.types["pub struct NewOrder { name: String }\n".len..],
        }, .said = "rust_data_unread: Option<Cents>" },
        // One that holds a list of itself is read once.
        .{ .parts = .{
            .types = "pub struct NewOrder { parts: Vec<NewOrder> }\n" ++
                good.types["pub struct NewOrder { name: String }\n".len..],
        }, .said = null },
        .{ .parts = .{
            .handle = "pub fn handle(ctx: &HandleCtx<NoData, Row>) -> Status { Status::Ok }\n",
        }, .said = "rust_prefetched_other: Row" },
        .{ .parts = .{
            .handle = "pub fn handle(ctx: &HandleCtx<NoData, Prefetched>) -> String { a }\n",
        }, .said = "rust_status_unread: String" },
        .{ .parts = .{
            .types = "pub enum Status { Ok, Sold(i64) }\n" ++
                good.types[0 .. good.types.len - "pub enum Status { Ok, SoldOut }\n".len],
        }, .said = "rust_status_unread: Status" },
        .{ .parts = .{
            .prefetch = "pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) " ++
                "-> Prefetched {\n    let a = { 1 };\n    made(db)\n}\n",
        }, .said = "rust_prefetch_body: made(db)" },
        .{ .parts = .{
            .types = "pub struct NewOrder { name: String }\nuse crate::rows::Row;\n" ++
                good.types["pub struct NewOrder { name: String }\nstruct Row { id: Id }\n".len..],
        }, .said = "rust_struct_use_unread: crate::rows::Row" },
        .{ .parts = .{
            .types = "pub struct NewOrder { name: String }\nstruct Row(Id);\n" ++
                good.types["pub struct NewOrder { name: String }\nstruct Row { id: Id }\n".len..],
        }, .said = "rust_row_unread: Option<Row>" },
        .{ .parts = .{
            .prefetch = "pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) " ++
                "-> Prefetched {\n    Prefetched { order: db.query(ORDER, params![]), " ++
                "all: db.query_all(\"SELECT 1\", params![]) }\n}\n",
        }, .said = "sql_not_literal: ORDER" },
        .{ .parts = .{
            .prefetch = "pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) " ++
                "-> Prefetched {\n    Prefetched { order: db.query(\"SELECT 1\", &given), " ++
                "all: db.query_all(\"SELECT 1\", params![]) }\n}\n",
        }, .said = "rust_parameters_unread: &given" },
        // A read is held against the field it is given to, in any order: the
        // first is `all`, whose rows are of no struct that is read.
        .{ .parts = .{
            .types = "pub struct NewOrder { name: String }\nstruct Bad(Id);\n" ++
                "struct Row { id: Id }\n" ++
                "pub struct Prefetched { order: Option<Row>, all: Vec<Bad> }\n" ++
                "pub enum Status { Ok, SoldOut }\n",
            .prefetch = "pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) " ++
                "-> Prefetched {\n    Prefetched { all: db.query_all(ALL, params![]), " ++
                "order: db.query(\"SELECT 1\", params![]) }\n}\n",
        }, .said = "rust_row_unread: Vec<Bad>" },
        // Said already, and once.
        .{ .parts = .{
            .prefetch = "pub fn prefetch(ctx: &PrefetchCtx<NewOrder>) -> Row2 { a }\n",
        }, .said = "prefetch_struct_unread: [prefetch] .order" },
    }) |case| {
        const said = try test_said(arena, &.{"src/a.rs"}, &.{try case.parts.text(arena)});
        try testing.expectEqual(@intFromBool(case.said != null), said.len);
        if (case.said) |expected| try testing.expectEqualStrings(expected, said[0]);
    }
}

test "reads: a worker, a cron, and lifecycles in two files" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const head = "struct Row { id: Id }\n// [worker] .charge\n// timeout 30s\n// failed .lost\n";
    for ([_]struct { worker: []const u8, said: []const u8 }{
        .{
            .worker = "pub fn charge(ctx: &WorkerCtx<NoData>) -> Named { a }\n",
            .said = "rust_context_unread: &WorkerCtx<NoData>",
        },
        .{
            .worker = "pub fn charge(ctx: &WorkerCtx<Card>, db: &mut WorkerDb) -> Named { a }\n",
            .said = "rust_data_unread: Card",
        },
        .{
            .worker = "pub fn charge(ctx: &WorkerCtx<NoData>, db: &mut WorkerDb) -> Named {\n" ++
                "    db.query(\"SELECT 1\", params![])\n}\n",
            .said = "rust_row_unread: query",
        },
        // No type is named: nothing is looked for by the call's own name.
        .{
            .worker = "pub fn charge(ctx: &WorkerCtx<NoData>, db: &mut WorkerDb) -> Named {\n" ++
                "    db.query::<>(\"SELECT 1\", params![])\n}\nuse crate::db::query;\n",
            .said = "rust_row_unread: query",
        },
        .{
            .worker = "pub fn charge(ctx: &WorkerCtx<NoData>, db: &mut WorkerDb) -> Named {\n" ++
                "    db.query_all::<(i64, i64)>(\"SELECT 1\", params![])\n}\n",
            .said = "rust_row_unread: (i64, i64)",
        },
    }) |case| {
        const source = try std.mem.concat(arena, u8, &.{ head, case.worker });
        const said = try test_said(arena, &.{"src/a.rs"}, &.{source});
        try testing.expectEqual(1, said.len);
        try testing.expectEqualStrings(case.said, said[0]);
    }

    const cron = "pub struct Due { a: i64 }\npub struct Prefetched {}\npub enum Status { Ok }\n" ++
        "// [cron] .sweep\n// every 1h\n\n// [prefetch] .sweep\n" ++
        "pub fn prefetch(_: &PrefetchCtx<NoData>, _: &mut PrefetchDb) -> Prefetched " ++
        "{ Prefetched {} }\n// [handle] .sweep\n" ++
        "pub fn handle(ctx: &HandleCtx<Due, Prefetched>, db: &mut WriteDb) -> Status { a }\n";
    const said_cron = try test_said(arena, &.{"src/a.rs"}, &.{cron});
    try testing.expectEqual(1, said_cron.len);
    try testing.expectEqualStrings("rust_cron_data: Due", said_cron[0]);

    const whole = try (test_parts{ .last = "" }).text(arena);
    const said_apart = try test_said(
        arena,
        &.{ "src/a.rs", "src/b.rs" },
        &.{ whole, (test_parts{}).last },
    );
    try testing.expectEqual(1, said_apart.len);
    try testing.expectEqualStrings("rust_lifecycles_apart: [render] .order", said_apart[0]);
}

/// A file whose structs others use, and what is in none of them.
const test_shared =
    \\use crate::list::deep::Deep;
    \\pub struct Row { id: Id }
    \\pub struct NewOrder { name: String, deep: Option<Deep>, more: Vec<NewOrder> }
    \\pub struct Prefetched { order: Option<Row>, all: Vec<Row> }
    \\pub enum Status { Ok, SoldOut }
    \\
;
const test_deep = "pub struct Deep { pub at: i64 }\n";

/// What is said of `a.rs`, of these types and then an action or a worker,
/// beside the two files above.
fn test_shared_said(
    arena: std.mem.Allocator,
    types: []const u8,
    rest: []const u8,
) ![]const []const u8 {
    return test_said(
        arena,
        &.{ "src/a.rs", "src/shared.rs", "src/list/deep.rs" },
        &.{ try std.mem.concat(arena, u8, &.{ types, rest }), test_shared, test_deep },
    );
}

test "reads: an action's rows and data of another file, and what stays its own" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const whole = try (test_parts{ .types = "" }).text(arena);
    const data = "pub struct NewOrder { name: String }\n";
    const row = "struct Row { id: Id }\n";
    const prefetched = "pub struct Prefetched { order: Option<Row>, all: Vec<Row> }\n";
    const status = "pub enum Status { Ok, SoldOut }\n";
    const held = "pub struct NewOrder { item: Vec<Deep> }\n";
    const form = "rust_struct_use_form: ";
    for ([_]struct { types: []const u8, said: ?[]const u8 }{
        // The one form, alone and in braces; the data holds another's.
        .{ .types = "use crate::shared::{help, NewOrder, Row};\n" ++ prefetched ++
            status, .said = null },
        .{ .types = "use crate::shared::Row;\nuse crate::list::deep::Deep;\n" ++
            held ++ prefetched ++ status, .said = null },
        // The others, where the `use` or the path is written.
        .{
            .types = "use crate::shared::NewOrder as Order;\nuse crate::shared::Row as R;\n" ++
                data ++ "pub struct Prefetched { order: Option<R>, all: Vec<R> }\n" ++ status,
            .said = form ++ "crate::shared::Row as R",
        },
        .{
            .types = "use crate::shared::*;\n" ++ data ++ prefetched ++ status,
            .said = form ++ "crate::shared::*",
        },
        .{
            .types = "use super::shared::NewOrder;\n" ++ row ++ prefetched ++ status,
            .said = form ++ "super::shared::NewOrder",
        },
        .{
            .types = data ++ row ++ "pub struct Prefetched { order: Option<Row>, " ++
                "all: Vec<crate::shared::Row> }\n" ++ status,
            .said = form ++ "crate::shared::Row",
        },
        .{
            .types = "pub struct NewOrder { item: Option<crate::list::deep::Deep> }\n" ++ row ++
                prefetched ++ status,
            .said = form ++ "crate::list::deep::Deep",
        },
        .{
            .types = "use crate::gone::Deep;\n" ++ held ++ row ++ prefetched ++ status,
            .said = "rust_struct_use_unread: crate::gone::Deep",
        },
        // A `use` the build has no type to read by is none of its business.
        .{
            .types = "use crate::shared::*;\nuse super::shared::Row as Other;\n" ++
                "use crate::gone::Help;\n" ++ data ++ row ++ prefetched ++ status,
            .said = null,
        },
        // A field of a type that is no struct of the project's is the SDK's.
        .{
            .types = "use crate::shared::*;\npub struct NewOrder { id: Id, at: std::time::T }\n" ++
                row ++ prefetched ++ status,
            .said = null,
        },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.types});
        const said = try test_shared_said(arena, case.types, whole);
        try testing.expectEqual(@intFromBool(case.said != null), said.len);
        if (case.said) |expected| try testing.expectEqualStrings(expected, said[0]);
    }

    // The statuses and the struct of the reads are of the action's file.
    const of_reads = try test_shared_said(
        arena,
        "use crate::shared::Prefetched;\n" ++ data ++ status,
        whole,
    );
    try testing.expectEqual(1, of_reads.len);
    try testing.expectEqualStrings("prefetch_struct_unread: [prefetch] .order", of_reads[0]);
    const of_statuses = try test_shared_said(
        arena,
        "use crate::shared::Status;\n" ++ data ++ row ++ prefetched,
        whole,
    );
    try testing.expectEqual(1, of_statuses.len);
    try testing.expectEqualStrings("rust_status_unread: Status", of_statuses[0]);
}

test "reads: a worker's row and data of another file, and each other way to name them" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_]struct { use: []const u8, data: []const u8, row: []const u8, said: ?[]const u8 }{
        .{
            .use = "use crate::shared::{NewOrder, Row};",
            .data = "NewOrder",
            .row = "Row",
            .said = null,
        },
        .{
            .use = "use crate::shared::NewOrder as Order;",
            .data = "Order",
            .row = "Row",
            .said = "rust_struct_use_form: crate::shared::NewOrder as Order",
        },
        .{
            .use = "use crate::shared::NewOrder;",
            .data = "NewOrder",
            .row = "crate::shared::Row",
            .said = "rust_struct_use_form: crate::shared::Row",
        },
        .{
            .use = "",
            .data = "crate::shared::NewOrder",
            .row = "Row",
            .said = "rust_struct_use_form: crate::shared::NewOrder",
        },
        .{
            .use = "use crate::shared::{NewOrder, Status};",
            .data = "NewOrder",
            .row = "Status",
            .said = "rust_struct_use_unread: Status",
        },
        // Of another crate, by `as`: no struct of the project's.
        .{
            .use = "use other::rows::Line as Row;",
            .data = "NoData",
            .row = "Row",
            .said = "rust_row_unread: Row",
        },
        // One inside the function is not at the file's top, and is not read.
        .{
            .use = "fn help() { use crate::shared::Row; }",
            .data = "NoData",
            .row = "Row",
            .said = "rust_row_unread: Row",
        },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.use});
        const worker = try std.fmt.allocPrint(
            arena,
            "\n// [worker] .charge\n// timeout 30s\n// failed .lost\n" ++
                "pub fn charge(ctx: &WorkerCtx<{s}>, db: &mut WorkerDb) -> Named {{\n" ++
                "    db.query::<{s}>(\"SELECT 1\", params![])\n}}\n",
            .{ case.data, case.row },
        );
        const said = try test_shared_said(arena, case.use, worker);
        try testing.expectEqual(@intFromBool(case.said != null), said.len);
        if (case.said) |expected| try testing.expectEqualStrings(expected, said[0]);
    }
}

test "reads: what is wrong in another file's struct is said there, once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const good = (test_parts{}).types["pub struct NewOrder { name: String }\n".len..];
    const first = try (test_parts{
        .types = try std.mem.concat(arena, u8, &.{ "use crate::shared::NewOrder;\n", good }),
    }).text(arena);
    const second = try std.mem.replaceOwned(u8, arena, first, ".order", ".other");
    for ([_]struct { shared: []const u8, said: []const u8 }{
        .{
            .shared = "use crate::list::Deep as D;\npub struct NewOrder { deep: D }\n",
            .said = "rust_struct_use_form: crate::list::Deep as D",
        },
        .{
            .shared = "pub struct Cents(i64);\npub struct NewOrder { total: Vec<Cents> }\n",
            .said = "rust_data_unread: Vec<Cents>",
        },
    }) |case| {
        const said = try test_said(
            arena,
            &.{ "src/a.rs", "src/b.rs", "src/shared.rs" },
            &.{ first, second, case.shared },
        );
        try testing.expectEqual(1, said.len);
        try testing.expectEqualStrings(case.said, said[0]);
    }
}

test "reads: Rust beside another language is refused, once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const whole = try (test_parts{}).text(arena);
    for ([_]struct { path: []const u8, source: []const u8 }{
        .{
            .path = "src/b.ts",
            .source = "// [render] .b\nexport function b(ctx, page) { page.html(``, {}); }\n",
        },
        .{ .path = "src/b.zig", .source = "// [render] .b\npub fn b(ctx: *Ctx) void {}\n" },
    }) |other| {
        const said =
            try test_said(arena, &.{ "src/a.rs", other.path }, &.{ whole, other.source });
        try testing.expectEqual(1, said.len);
        try testing.expectEqualStrings("rust_beside_language: [route] .order", said[0]);
    }
}

test "reads: a file's name and an action's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const helper = "fn help() {}\n";
    for ([_]struct { path: []const u8, good: bool }{
        .{ .path = "src/orders.rs", .good = true },
        .{ .path = "src/orders/main.rs", .good = true },
        // Taken only in a project that has a worker.
        .{ .path = "src/worker.rs", .good = true },
        .{ .path = "src/main.rs", .good = false },
        .{ .path = "src/charge-card.rs", .good = false },
        .{ .path = "src/type.rs", .good = false },
        .{ .path = "src/2026/orders.rs", .good = false },
        .{ .path = "src/Orders.rs", .good = false },
        .{ .path = "src/" ++ product.package ++ ".rs", .good = false },
        // `list` is a folder too, of the second file.
        .{ .path = "src/list.rs", .good = false },
    }) |case| {
        const said = try test_said(arena, &.{ case.path, "src/list/a.rs" }, &.{ helper, helper });
        try testing.expectEqual(@intFromBool(!case.good), said.len);
        if (!case.good) try testing.expectEqualStrings("rust_file_name: fn help() {}", said[0]);
    }

    const named = "// [worker] .match\n// timeout 30s\n// failed .lost\n" ++
        "pub fn charge(ctx: &WorkerCtx<NoData>, db: &mut WorkerDb) -> Named { a }\n";
    const said = try test_said(arena, &.{"src/worker.rs"}, &.{named});
    try testing.expectEqual(2, said.len);
    try testing.expectEqualStrings("rust_file_name: // [worker] .match", said[0]);
    try testing.expectEqualStrings("action_name_reserved: [worker] .match", said[1]);
}
