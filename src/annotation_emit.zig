//! The generated files, written (`generated_write`): the project file the
//! server is compiled with and the manifest a sidecar's table is made from.
//! Their text is made in the application's own `compile_emit.zig`, which the
//! build takes; here is what it may not do: read where the build runs, say a
//! diagnostic, write a file.

const std = @import("std");
const assert = std.debug.assert;
const http = @import("dte/http.zig");
const protocol = @import("dte/protocol.zig");
const compile = @import("compile");
const diagnostic = @import("build_diagnostic.zig");
const annotation_client = @import("annotation_client.zig");
const TextsMaker = @import("compile_facts_scan.zig").TextsMaker;

const emit = compile.emit;
const scanner = @import("annotation_scanner.zig");
const Annotation = scanner.Annotation;
const Diagnostic = scanner.Diagnostic;
const Diagnostics = scanner.Diagnostics;
const Kind = scanner.Kind;
const OperationEntry = scanner.OperationEntry;
const OperationStatuses = scanner.OperationStatuses;
const Phase = scanner.Phase;
const WorkerTarget = scanner.WorkerTarget;

comptime {
    // The application's numbers are the server's.
    assert(compile.limits.operations_max == protocol.operations_max);
    assert(compile.limits.statuses_max == protocol.statuses_max);
    assert(compile.limits.worker_operations_max == protocol.worker_operations_max);
    assert(compile.limits.body_max_floor == http.body_max_floor);
    assert(compile.limits.body_max_ceiling == http.body_max_ceiling);
    // And it takes every file the scan reads.
    assert(compile.limits.source_bytes_max == diagnostic.file_size_max);
}

pub const statuses_framework = emit.statuses_framework;
pub const worker_declared = emit.worker_declared;
pub const registry_derive_mutations = emit.registry_derive_mutations;
pub const emit_is_worker = emit.emit_is_worker;
pub const manifest_text = emit.manifest_text;
pub const emit_manifest_function = emit.emit_manifest_function;
pub const emit_manifest_worker = emit.emit_manifest_worker;
pub const emit_manifest_cron = emit.emit_manifest_cron;
pub const emit_manifest_queries = emit.emit_manifest_queries;
pub const emit_routes_section = emit.emit_routes_section;
pub const BoundPhase = emit.BoundPhase;
pub const HandlerBinding = emit.HandlerBinding;
pub const emit_handlers = emit.emit_handlers;
pub const emit_handler_phase = emit.emit_handler_phase;
pub const build_digest = emit.build_digest;
pub const server_digest = emit.server_digest;
pub const project_zig_digest_write = emit.project_zig_digest_write;
pub const manifest_file_text = emit.manifest_file_text;
pub const emit_worker_timeouts_section = emit.emit_worker_timeouts_section;
pub const emit_worker_failures_section = emit.emit_worker_failures_section;
pub const emit_worker_operations_section = emit.emit_worker_operations_section;
pub const emit_cron_intervals_section = emit.emit_cron_intervals_section;
pub const pack_text = emit.pack_text;
pub const emit_live_section = emit.emit_live_section;
pub const emit_prefetch_keys_section = emit.emit_prefetch_keys_section;

/// The project's status list (`compile_emit.statuses_collect`). A status
/// that cannot be one, and the status that passes the limit, are added to
/// `diagnostics`, where the `[handle]` that returns it names it.
/// `op_statuses` have their places.
pub fn statuses_collect(
    allocator: std.mem.Allocator,
    diagnostics: *Diagnostics,
    annotations: []const Annotation,
    op_statuses: []const OperationStatuses,
) !std.ArrayList([]const u8) {
    var refused = std.ArrayList(emit.StatusRefused).init(allocator);
    defer refused.deinit();

    const statuses = try emit.statuses_collect(allocator, &refused, op_statuses);
    for (refused.items) |one| diagnostics.add(status_diagnostic(
        switch (one.why) {
            .name_invalid => .status_name_invalid,
            .too_many => .statuses_too_many,
        },
        annotations,
        &op_statuses[one.operation],
        one.index,
    ));
    return statuses;
}

/// A diagnostic about the status at `index` of those `operation`'s
/// `[handle]` returns: at where its body names it, under its annotation.
fn status_diagnostic(
    kind: Kind,
    annotations: []const Annotation,
    operation: *const OperationStatuses,
    index: usize,
) Diagnostic {
    const handle = for (annotations) |ann| {
        if (ann.phase != .execute) continue;
        if (std.mem.eql(u8, ann.operation, operation.operation)) break ann;
    } else unreachable; // A status is read from a [handle].
    // A status the framework's are not is read from a body: a skipped
    // [handle] returns only `ok`.
    assert(handle.binding == .function);
    assert(operation.places.len == operation.statuses.len);
    return diagnostic.make(kind, handle.file_index, operation.places[index], .{
        .annotation = handle.span,
        .name = operation.statuses[index],
    });
}

/// `path`, from the folder the build runs in.
fn folder_of(arena: std.mem.Allocator, path: []const u8) !emit.Folder {
    return .{ .path = path, .root = try std.process.getCwdAlloc(arena) };
}

pub fn handler_bindings_collect(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    out_dir: []const u8,
) ![]const HandlerBinding {
    const folder = try folder_of(arena, out_dir);
    return emit.handler_bindings_collect(arena, annotations, registry, targets, folder);
}

pub fn handler_phase_bound(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    operation: []const u8,
    phase: Phase,
    out_dir: []const u8,
) !?BoundPhase {
    const folder = try folder_of(arena, out_dir);
    return emit.handler_phase_bound(arena, annotations, operation, phase, folder);
}

pub fn project_zig_text(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    statuses: []const []const u8,
    body_max: ?u32,
    out_dir: []const u8,
) ![]const u8 {
    return emit.project_zig_text(
        arena,
        annotations,
        registry,
        targets,
        statuses,
        body_max,
        try folder_of(arena, out_dir),
    );
}

/// Write the project file and the manifest, each with the digest of
/// both (`build_digest`). The project file is everything about a project
/// that is compiled into its server. It imports only `std` and the
/// project's own native handlers, so it is the same text wherever the
/// project lives; the framework supplies the types of its tables
/// (`dte/project.zig`). The manifest is what the language adapters
/// generate a sidecar's table from. One is never written without the
/// other: a server and a sidecar's table are of one build, or say not.
pub fn generated_write(
    allocator: std.mem.Allocator,
    project_zig_path: []const u8,
    manifest_path: []const u8,
    annotations: []const Annotation,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    statuses: []const []const u8,
    op_statuses: []const OperationStatuses,
    body_max: ?u32,
    run_dir: ?[]const u8,
    /// Both texts, when something else made them (`compile_facts_scan.TextsMaker`).
    made_already: ?emit.Texts,
    texts_maker: ?TextsMaker,
    embedded: struct {
        /// The project file's text for the files the server serves
        /// (`annotation_files.project_text`); empty when there is none.
        served: []const u8,
        /// The same as `dev`'s server is compiled with
        /// (`project_text_learned`): given in development.
        served_learned: ?[]const u8,
        /// Write the project file with that one.
        learned: bool,
        /// For the project's tables (`annotation_migrations.project_text`),
        /// and what it packs.
        rest: []const u8,
    },
) !struct {
    /// Of the build: what its handlers state in READY.
    build: u128,
    /// Of the project file as `dev`'s server is compiled with it.
    learned: ?u128,
} {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const out_dir = std.fs.path.dirname(project_zig_path) orelse ".";
    const made = made_already orelse try emit.texts_of(arena, &.{
        .annotations = annotations,
        .registry = registry,
        .targets = targets,
        .statuses = statuses,
        .op_statuses = op_statuses,
        .body_max = body_max,
        .folder = try folder_of(arena, out_dir),
    });
    if (texts_maker) |maker| if (maker.made) |tell| tell(maker.context, &made);
    const tables = made.project;
    const project_text = try std.mem.concat(arena, u8, &.{
        tables, embedded.served, embedded.rest,
    });
    const manifest = try annotation_client.manifest_run_add(arena, made.manifest, run_dir);
    const digest = build_digest(project_text, manifest);
    const learned_text: ?[]const u8 = if (embedded.served_learned) |served|
        try std.mem.concat(arena, u8, &.{ tables, served, embedded.rest })
    else
        null;
    const learned = if (learned_text) |text| server_digest(text) else null;

    const written_text = if (embedded.learned) learned_text.? else project_text;
    var project_file = std.ArrayList(u8).init(arena);
    try project_file.appendSlice(written_text);
    try project_zig_digest_write(
        project_file.writer(),
        if (embedded.learned) learned.? else digest,
    );
    const manifest_file = try manifest_file_text(arena, manifest, digest);

    // Pair assertions: each file is the text hashed and the digest, the
    // project file's after its text, the manifest's on its second line.
    assert(std.mem.startsWith(u8, project_file.items, written_text));
    const digest_line_end = std.mem.indexOfScalarPos(u8, manifest_file, 2, '\n').? + 1;
    assert(std.mem.eql(u8, manifest_file[0..2], manifest[0..2]));
    assert(std.mem.eql(u8, manifest_file[digest_line_end..], manifest[2..]));

    {
        const file = try std.fs.cwd().createFile(project_zig_path, .{});
        defer file.close();

        try file.writeAll(project_file.items);
    }
    {
        const file = try std.fs.cwd().createFile(manifest_path, .{});
        defer file.close();

        try file.writeAll(manifest_file);
    }
    return .{ .build = digest, .learned = learned };
}
