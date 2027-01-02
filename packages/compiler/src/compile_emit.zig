//! The text of the generated files, made of a scan's lists
//! (`compile_scan.zig`): the project file a server is compiled with and the
//! manifest a sidecar's table is made from, each section of them, and the
//! digest of both. Nothing here reads a source file, a disk or the folder
//! the program runs in, and nothing refuses a project: what a project is was
//! held to the rules by then. The build writes the files
//! (`src/annotation_emit.zig`).
//!
//! Only `std` and the files beside this one are imported: the application's
//! actions take it too. So two things of the server are written here a
//! second time, each held to the server's by a test
//! (`src/compile_emit_test.zig`): the registry's checksum and the order of
//! the routes.

const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");
const scan = @import("compile_scan.zig");
const take = @import("compile_take.zig");

const Annotation = scan.Annotation;
const OperationEntry = scan.OperationEntry;
const OperationStatuses = scan.OperationStatuses;
const Phase = scan.Phase;
const PrefetchKey = scan.PrefetchKey;
const PrefetchQuery = scan.PrefetchQuery;
const Read = take.Read;
const ServerParam = scan.ServerParam;
const WorkerTarget = scan.WorkerTarget;
const registry_value_root = scan.registry_value_root;
const registry_name_root = "root";
const runtime_known = scan.runtime_known;
const runtime_of = scan.runtime_of;
const snake_case_valid = scan.snake_case_valid;
const status_name_reserved = scan.status_name_reserved;
const string_less = scan.string_less;
const worker_timeout_ms = scan.worker_timeout_ms;

/// Both files of a project, before what the build adds to them: the files it
/// serves, its tables' migrations, the digest.
pub const Texts = struct {
    /// `project_zig_text` and `operation_statuses_text`.
    project: []const u8,
    /// `manifest_text`.
    manifest: []const u8,
};

/// What both files are written from.
pub const Input = struct {
    annotations: []const Annotation,
    /// With what the annotations say of each (`registry_derive_mutations`).
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    /// `statuses_collect` of the next.
    statuses: []const []const u8,
    op_statuses: []const OperationStatuses,
    body_max: ?u32,
    /// Where the project file is written.
    folder: Folder,
};

pub fn texts_of(arena: std.mem.Allocator, input: *const Input) !Texts {
    // Every assert below this on what is written from holds because of it.
    assert(try emittable(arena, input) == null);
    const project = try project_zig_text(
        arena,
        input.annotations,
        input.registry,
        input.targets,
        input.statuses,
        input.body_max,
        input.folder,
    );
    const statuses = try operation_statuses_text(arena, input.op_statuses, input.registry);
    return .{
        .project = try std.mem.concat(arena, u8, &.{ project, statuses }),
        .manifest = try manifest_text(
            arena,
            input.annotations,
            input.targets,
            input.op_statuses,
            input.body_max,
        ),
    };
}

/// The input of a project's lists (`compile_take.scan_of_project`), or why
/// nothing can be written from them.
pub fn input_of_scan(
    arena: std.mem.Allocator,
    project: *const take.Scan,
    folder: Folder,
) !union(enum) { input: Input, refused: Unemittable } {
    const registry = try arena.alloc(OperationEntry, project.registry.len);
    for (project.registry, registry) |*from, *entry| {
        entry.* = .{ .name = from.name, .value = from.value };
    }
    // Asked before the registry is filled, which goes by the names.
    if (registry_refused(registry)) |why| return .{ .refused = why };
    registry_derive_mutations(registry, project.annotations, project.reads, project.targets);

    var statuses_refused = std.ArrayList(StatusRefused).init(arena);
    const statuses = try statuses_collect(arena, &statuses_refused, project.statuses);
    const input: Input = .{
        .annotations = project.annotations,
        .registry = registry,
        .targets = project.targets,
        .statuses = statuses.items,
        .op_statuses = project.statuses,
        .body_max = project.options.body_max,
        .folder = folder,
    };
    if (try emittable(arena, &input)) |why| return .{ .refused = why };
    assert(statuses_refused.items.len == 0);
    return .{ .input = input };
}

// =====================================================================
// What a project must be for its files to be written
// =====================================================================

/// Why no file can be written from an input. Each is a condition that the
/// scan's rules have held a project to, and that an emitter counts on.
///
/// The application makes the lines of each action with no more of the others at
/// hand than they follow from (`make_part`). There it asks all of these, and
/// the seal asks the two that no action has by itself, each marked so.
pub const Unemittable = enum {
    /// Not the server's (`limits`).
    body_max,
    /// The registry has no `root` with the number 0, or has nothing.
    registry_root,
    /// Its numbers are not in order, or one is twice or too high.
    registry_order,
    /// A name that is no action's, or is there twice: this the seal asks.
    registry_name,
    /// A status that cannot be one, or more than a project has.
    status,
    /// An annotation's action has no number: the seal asks it.
    action_unnumbered,
    /// Its file is of no language that has handlers.
    file_language,
    /// A route's address does not begin with `/`.
    route_pattern,
    /// It binds what its phase does not (`binding_emittable`).
    binding,
    /// A worker with no timeout or no failure action, or a schedule with no
    /// interval.
    directive_missing,
    /// A query is returned under no name.
    prefetch_key,
    /// Not every query says where the server takes its values from.
    prefetch_server_queries,
    /// The registry has for a worker what no annotation says is one.
    worker_undeclared,
    /// A worker that runs on a schedule.
    worker_scheduled,
    /// A page is sent again of a worker, or of an action that writes.
    live_writes,
    /// A worker names what has no number, which its own part finds, or another
    /// worker, which that one's does: it is told that it is named.
    worker_names_other,
    /// It names one twice, or more than it may.
    worker_names_many,
    /// An action in the server's own language that is no request, lacks a
    /// phase of one, or has one in another language or under no function.
    native,
};

/// The first condition of an emitter that `input` does not hold, or null:
/// then both files are written without stopping. Asked of what comes in from
/// outside (`compile_files.zig`) and asserted where it is written
/// (`texts_of`).
pub fn emittable(arena: std.mem.Allocator, input: *const Input) !?Unemittable {
    if (input.body_max) |limit| if (!body_max_emittable(limit)) return .body_max;
    if (registry_refused(input.registry)) |why| return why;
    // It is no action: it neither writes nor runs.
    if (input.registry[0].mutation or input.registry[0].worker) return .registry_root;
    if (!statuses_emittable(input.statuses, input.op_statuses)) return .status;
    for (input.annotations) |*ann| {
        if (annotation_refused(input.registry, ann)) |why| return why;
    }
    for (input.registry) |*entry| {
        if (!entry.worker) continue;
        if (!worker_declared(input.annotations, entry.name)) return .worker_undeclared;
    }
    if (targets_refused(input.registry, input.targets)) |why| return why;
    for (input.registry) |*entry| {
        if (!try native_emittable(arena, input, entry.name)) return .native;
    }
    return null;
}

fn body_max_emittable(limit: u32) bool {
    return limit >= limits.body_max_floor and limit <= limits.body_max_ceiling;
}

fn registry_refused(registry: []const OperationEntry) ?Unemittable {
    if (registry.len == 0) return .registry_root;
    const root = &registry[0];
    if (root.value != registry_value_root) return .registry_root;
    if (!std.mem.eql(u8, root.name, registry_name_root)) return .registry_root;
    for (registry[1..], registry[0 .. registry.len - 1]) |*entry, *before| {
        if (entry.value <= before.value) return .registry_order;
    }
    // Before the names, which are as many at most.
    if (registry[registry.len - 1].value > limits.operations_max) return .registry_order;
    for (registry, 0..) |*entry, index| {
        if (!snake_case_valid(entry.name)) return .registry_name;
        for (registry[0..index]) |*before| {
            if (std.mem.eql(u8, entry.name, before.name)) return .registry_name;
        }
    }
    return null;
}

fn statuses_emittable(
    statuses: []const []const u8,
    op_statuses: []const OperationStatuses,
) bool {
    if (statuses.len < statuses_framework.len) return false;
    if (statuses.len > limits.statuses_max) return false;
    for (op_statuses) |*operation| for (operation.statuses) |name| {
        if (!status_valid(name)) return false;
    };
    return true;
}

fn status_valid(name: []const u8) bool {
    return snake_case_valid(name) and !status_name_reserved(name);
}

/// What is wrong with one annotation, by itself and by its action's entry.
fn annotation_refused(registry: []const OperationEntry, ann: *const Annotation) ?Unemittable {
    const entry = entry_find(registry, ann.operation) orelse return .action_unnumbered;
    if (runtime_known(ann.file) == null) return .file_language;
    if (ann.route_match) |*match| {
        if (!std.mem.startsWith(u8, match.pattern, "/")) return .route_pattern;
    }
    if (!binding_emittable(ann)) return .binding;
    if (ann.phase == .worker) {
        if (ann.timeout_ms == null or ann.failed == null) return .directive_missing;
    }
    if (ann.phase == .cron) {
        if (ann.every_ms == null) return .directive_missing;
        if (entry.worker) return .worker_scheduled;
    }
    if (ann.live and (entry.worker or entry.mutation)) return .live_writes;
    for (ann.prefetch_keys) |*key| if (key.key.len == 0) return .prefetch_key;
    if (ann.prefetch_server_queries.len != ann.prefetch_queries.len) {
        return .prefetch_server_queries;
    }
    return null;
}

/// Whether an annotation binds what its phase does: a `[cron]` nothing, a
/// `[handle]` a function or none, every other a function, which is after it.
fn binding_emittable(ann: *const Annotation) bool {
    return switch (ann.binding) {
        .none => ann.phase == .cron,
        .skipped => ann.phase == .execute,
        .function => |*function| ann.phase != .cron and function.name.len > 0 and
            function.line > ann.line,
        .refused => false,
    };
}

/// Every action a worker names is one the framework submits for it, and each
/// worker calls no more than it may, none twice.
fn targets_refused(
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
) ?Unemittable {
    for (targets, 0..) |*target, index| {
        const entry = entry_find(registry, target.operation) orelse return .worker_names_other;
        if (entry.worker or !entry.submitted) return .worker_names_other;
        if (target.failure) continue;
        var calls: u32 = 1;
        for (targets[0..index]) |*before| {
            if (before.failure) continue;
            if (!std.mem.eql(u8, before.worker, target.worker)) continue;
            if (std.mem.eql(u8, before.operation, target.operation)) return .worker_names_many;
            calls += 1;
        }
        if (calls > limits.worker_operations_max) return .worker_names_many;
    }
    return null;
}

/// Of an action that runs in the server: a request, with each of its four
/// phases in a file of Zig that the project file can name. Of another, true.
fn native_emittable(arena: std.mem.Allocator, input: *const Input, name: []const u8) !bool {
    const first = annotation_find(input.annotations, name, null) orelse return true;
    if (runtime_of(first.file) != .native or first.zig_in_process) return true;
    if (operation_kind(input.annotations, input.targets, name) != .request) return false;
    for ([_]Phase{ .translate, .prefetch, .execute, .render }) |phase| {
        const ann = annotation_find(input.annotations, name, phase) orelse return false;
        if (ann.binding != .function) {
            // Only a handle may have none (`binding_emittable`).
            assert(phase == .execute);
            continue;
        }
        const relative = try path_from(arena, input.folder, ann.file);
        if (!std.mem.endsWith(u8, relative, ".zig")) return false;
    }
    return true;
}

fn entry_find(registry: []const OperationEntry, name: []const u8) ?*const OperationEntry {
    return for (registry) |*entry| {
        if (std.mem.eql(u8, entry.name, name)) break entry;
    } else null;
}

/// The first annotation of `operation`, of any phase or of one.
fn annotation_find(
    annotations: []const Annotation,
    operation: []const u8,
    phase: ?Phase,
) ?*const Annotation {
    return for (annotations) |*ann| {
        if (phase) |wanted| if (ann.phase != wanted) continue;
        if (std.mem.eql(u8, ann.operation, operation)) break ann;
    } else null;
}

/// Mark as reads the operations whose scanned `[handle]` cannot write,
/// as workers those with a `[worker]` phase, and as submitted those a
/// worker names (`targets`). `reads` are of the annotations, at their
/// indexes.
pub fn registry_derive_mutations(
    registry: []OperationEntry,
    annotations: []const Annotation,
    reads: []const Read,
    targets: []const WorkerTarget,
) void {
    for (registry) |*entry| {
        assert(entry.mutation);
        assert(!entry.worker);
        assert(!entry.submitted);
        if (entry.value == registry_value_root) {
            entry.mutation = false;
            continue;
        }
        entry.worker = worker_declared(annotations, entry.name);
        entry.submitted = worker_target_find(targets, entry.name) != null;
        // A worker that a worker names is both: `worker_targets_check`
        // refused it, and `emittable` does.
        // A worker has no [handle]: a mutation keeps it out of the
        // reads. A submitted operation's commit is in the log, with the
        // end of the run it records, whatever it writes.
        if (entry.worker or entry.submitted) continue;
        entry.mutation = for (annotations, reads) |ann, read| {
            if (ann.phase != .execute) continue;
            if (std.mem.eql(u8, ann.operation, entry.name)) break read.may_write;
        } else true;
    }
}

pub fn worker_declared(annotations: []const Annotation, name: []const u8) bool {
    assert(name.len > 0);
    for (annotations) |ann| {
        if (ann.phase == .worker and std.mem.eql(u8, ann.operation, name)) return true;
    }
    return false;
}

/// What a sidecar states of its registry in READY and the server compares:
/// CRC32 over each action in the order of its number, its number (two
/// bytes, the higher first), its name's length (one byte) and its name.
/// The server's own is `registry_checksum_entries` (`src/dte/protocol.zig`).
pub fn registry_checksum(registry: []const OperationEntry) u32 {
    assert(registry.len > 0);
    var checksum: u32 = 0;
    for (registry, 0..) |*entry, index| {
        // In the order of their numbers, none twice.
        if (index > 0) assert(entry.value > registry[index - 1].value);
        checksum = registry_checksum_add(checksum, entry.value, entry.name);
    }
    return checksum;
}

/// The checksum of a registry that goes on with one action more: `before` is
/// the one of those before it, 0 of none.
pub fn registry_checksum_add(before: u32, number: u16, name: []const u8) u32 {
    assert(name.len > 0);
    assert(name.len <= std.math.maxInt(u8));
    // A CRC32 is its state with every bit turned, which is how it goes on.
    var crc: std.hash.Crc32 = .{ .crc = ~before };
    var value: [2]u8 = undefined;
    std.mem.writeInt(u16, &value, number, .big);
    crc.update(&value);
    crc.update(&.{@intCast(name.len)});
    crc.update(name);
    return crc.final();
}

/// Of two patterns that match one address, the one with more fixed text
/// wins it, so it is first in the table. The server's own is `before`
/// (`src/dte/route_table.zig`).
pub fn route_before(a: []const u8, b: []const u8) std.math.Order {
    return std.math.order(route_exactness(b), route_exactness(a));
}

/// The segments of a pattern, those of fixed text counted twice.
pub fn route_exactness(pattern: []const u8) u32 {
    assert(pattern[0] == '/');
    var score: u32 = 0;
    var segments = std.mem.tokenizeScalar(u8, pattern, '/');
    while (segments.next()) |segment| {
        score += if (segment[0] == ':') 1 else 2;
    }
    return score;
}

/// Statuses every project has: `ok`, which every handler can return, and
/// which one with no function answers.
pub const statuses_framework = [_][]const u8{"ok"};

/// A status that cannot be the project's: the one at `index` of those the
/// operation at `operation` returns.
pub const StatusRefused = struct {
    why: enum { name_invalid, too_many },
    operation: usize,
    index: usize,
};

/// The project's status list: the framework's, then every status a
/// scanned `[handle]` returns, by name. A status crosses the wire as
/// its name and its number is stored nowhere, so unlike operations the
/// numbers may change from build to build. A status that cannot be
/// one, and the status that passes the limit, are added to `refused`:
/// a list with any there is not one to write a file from.
pub fn statuses_collect(
    allocator: std.mem.Allocator,
    refused: *std.ArrayList(StatusRefused),
    op_statuses: []const OperationStatuses,
) !std.ArrayList([]const u8) {
    const refused_before = refused.items.len;
    var statuses = std.ArrayList([]const u8).init(allocator);
    errdefer statuses.deinit();

    for (op_statuses, 0..) |*operation, at| {
        for (operation.statuses, 0..) |name, index| {
            if (!status_valid(name)) {
                try refused.append(.{ .why = .name_invalid, .operation = at, .index = index });
                continue;
            }
            if (string_in(statuses.items, name)) continue;
            if (string_in(&statuses_framework, name)) continue;
            if (statuses.items.len + statuses_framework.len == limits.statuses_max) {
                try refused.append(.{ .why = .too_many, .operation = at, .index = index });
            }
            try statuses.append(name);
        }
    }
    std.mem.sort([]const u8, statuses.items, {}, string_less);
    try statuses.insertSlice(0, &statuses_framework);
    if (refused.items.len == refused_before) assert(statuses.items.len <= limits.statuses_max);
    return statuses;
}

/// The `Status` enum of the project file.
pub fn emit_status_enum(w: anytype, statuses: []const []const u8) !void {
    assert(statuses.len <= limits.statuses_max);
    for (statuses_framework, statuses[0..statuses_framework.len]) |own, name| {
        assert(std.mem.eql(u8, own, name));
    }
    try status_enum_head(w);
    for (statuses[statuses_framework.len..], statuses_framework.len + 1..) |name, value| {
        try status_row(w, name, value);
    }
    try w.writeAll(status_enum_end);
}

/// With the framework's own, which are first whatever the others are.
pub fn status_enum_head(w: anytype) !void {
    try w.writeAll(
        \\/// Every status a handler of this project returns, plus the framework's
        \\/// own. A status crosses the wire as its name; the numbers are not
        \\/// stored anywhere and may change between builds.
        \\pub const Status = enum(u16) {
        \\
    );
    for (statuses_framework, 1..) |name, value| try status_row(w, name, value);
}

pub fn status_row(w: anytype, name: []const u8, value: usize) !void {
    assert(value > 0);
    assert(value <= limits.statuses_max);
    // It may be a word of Zig's (`error`, `test`): quoted then.
    try w.print("    {} = {d},\n", .{ std.zig.fmtId(name), value });
}

pub const status_enum_end = "};\n\n";

/// `Operation.is_worker`, as a method body inside the enum.
pub fn emit_is_worker(w: anytype, registry: []const OperationEntry) !void {
    assert(registry.len > 0);
    assert(!registry[0].worker);
    try is_worker_head(w);
    for (arms_worker) |worker| {
        var count: u32 = 0;
        for (registry) |entry| {
            if (entry.worker != worker) continue;
            try arm_row(w, entry);
            count += 1;
        }
        // An arm with no operations is not valid Zig. Root is never a
        // worker, so only the worker arm can be empty.
        if (count > 0) try arm_end(w, worker);
        if (count == 0) assert(worker);
    }
    try w.writeAll(switch_end);
}

pub fn is_worker_head(w: anytype) !void {
    try w.writeAll(
        \\    /// The operation is a worker: it has a [worker] phase, and is run
        \\    /// for a dispatch. A request never runs it. An operation with no
        \\    /// handler in the scan is not known to be one.
        \\    pub fn is_worker(op: Operation) bool {
        \\        return switch (op) {
        \\
    );
}

/// The arms of `is_mutation` and of `is_worker`, in the order they are in.
pub const arms_mutation = [_]bool{ false, true };
pub const arms_worker = [_]bool{ true, false };

/// An action in an arm.
pub fn arm_row(w: anytype, entry: OperationEntry) !void {
    try w.print("            .{},\n", .{std.zig.fmtId(entry.name)});
}

pub fn arm_end(w: anytype, answer: bool) !void {
    try w.print("            => {},\n", .{answer});
}

/// The end of either, after its last arm.
pub const switch_end = "        };\n    }\n";

fn emit_operations_section(
    w: anytype,
    registry: []const OperationEntry,
    statuses: []const []const u8,
) !void {
    assert(statuses.len >= statuses_framework.len);
    assert(statuses.len <= limits.statuses_max);
    assert(registry.len > 0);
    assert(registry[0].value == registry_value_root);
    assert(!registry[0].mutation);

    try operations_head(w);
    for (registry) |entry| try operation_row(w, entry);
    try is_mutation_head(w);
    for (arms_mutation) |mutation| {
        var count: u32 = 0;
        for (registry) |entry| {
            if (entry.mutation != mutation) continue;
            try arm_row(w, entry);
            count += 1;
        }
        // An arm with no operations is not valid Zig. Root is always a
        // read, so only the write arm can be empty.
        if (count > 0) try arm_end(w, mutation);
        if (count == 0) assert(mutation);
    }
    try w.writeAll(switch_end ++ "\n");
    try emit_is_worker(w, registry);
    try operations_end(w);
    try emit_status_enum(w, statuses);
    try emit_registry_checksum(w, registry);
}

pub fn operations_head(w: anytype) !void {
    try w.writeAll(
        \\/// The project's operations, from operations.json. A value stands for
        \\/// its operation on the wire and in every WAL entry, so it never
        \\/// changes and is never given to another name. New operations are
        \\/// assigned the next value by the scanner.
        \\pub const Operation = enum(u16) {
        \\
    );
}

pub fn operation_row(w: anytype, entry: OperationEntry) !void {
    // So may an action (`resume`): quoted here and wherever the
    // file writes `.name`.
    try w.print("    {} = {d},\n", .{ std.zig.fmtId(entry.name), entry.value });
}

pub fn is_mutation_head(w: anytype) !void {
    try w.writeAll(
        \\
        \\    /// Derived by the scanner from each [handle]: an operation is a
        \\    /// read only when its handler cannot write or dispatch. An
        \\    /// operation with no handler in the scan is a write.
        \\    pub fn is_mutation(op: Operation) bool {
        \\        return switch (op) {
        \\
    );
}

pub fn operations_end(w: anytype) !void {
    try w.writeAll(
        \\
        \\    pub fn from_string(name: []const u8) ?Operation {
        \\        const operations_count = @typeInfo(Operation).@"enum".fields.len;
        \\        @setEvalBranchQuota(1_000 + 2 * operations_count);
        \\        for (comptime std.enums.values(Operation)) |op| {
        \\            if (std.mem.eql(u8, @tagName(op), name)) return op;
        \\        }
        \\        return null;
        \\    }
        \\};
        \\
        \\
    );
}

pub fn emit_registry_checksum(w: anytype, registry: []const OperationEntry) !void {
    try checksum_row(w, registry_checksum(registry));
}

pub fn checksum_row(w: anytype, checksum: u32) !void {
    try w.writeAll(
        \\/// Checksum of the registry above, as the scanner computed it from
        \\/// operations.json. A sidecar reports the checksum of its registry
        \\/// in READY and the server refuses a different one. protocol.zig
        \\/// asserts at comptime that this equals the enum's own checksum.
        \\
    );
    try w.print(
        "pub const registry_checksum: u32 = 0x{x:0>8};\n",
        .{checksum},
    );
}

/// The annotation manifest as JSON, as it is hashed: the file written
/// has the build's digest besides (`manifest_file_text`).
/// This is the contract between the scanner and language adapters.
/// Annotations are sorted by file + line for deterministic output
/// regardless of filesystem directory walk order.
pub fn manifest_text(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    targets: []const WorkerTarget,
    op_statuses: []const OperationStatuses,
    body_max: ?u32,
) ![]const u8 {
    // Sort for deterministic output — filesystem walk order varies.
    const sorted = try arena.dupe(Annotation, annotations);
    std.mem.sort(Annotation, sorted, {}, struct {
        fn less(_: void, a: Annotation, b: Annotation) bool {
            const file_cmp = std.mem.order(u8, a.file, b.file);
            if (file_cmp != .eq) return file_cmp == .lt;
            return a.line < b.line;
        }
    }.less);

    var buf = std.ArrayList(u8).init(arena);
    const w = buf.writer();

    try manifest_head(w, body_max);
    for (sorted, 0..) |ann, index| {
        try manifest_entry(w, ann, targets, op_statuses, index == 0);
    }
    try w.writeAll(manifest_end);
    return buf.items;
}

pub const manifest_end = "\n  ]\n}\n";

pub fn manifest_head(w: anytype, body_max: ?u32) !void {
    // The project's body limit, for the SDK to refuse at `route` what
    // the server refuses (codegen.ts). Only when set: without it the
    // SDK has the framework's default.
    try w.writeAll("{\n");
    if (body_max) |limit| try w.print("  \"body_max\": {d},\n", .{limit});
    try w.writeAll("  \"annotations\": [\n");
}

/// One annotation. Each but the first has a comma before it, and no line's
/// end after it: that is the next one's, or the list's.
pub fn manifest_entry(
    w: anytype,
    ann: Annotation,
    targets: []const WorkerTarget,
    op_statuses: []const OperationStatuses,
    is_first: bool,
) !void {
    if (!is_first) try w.writeAll(",\n");
    // Line numbers are intentionally omitted from the committed manifest.
    // They churn on every unrelated handler edit and pollute the CI
    // `git diff --exit-code` drift check. Codegen locates function
    // bodies by searching for the `// [phase] .operation` annotation
    // marker, which is stable under line-number drift.
    // `runtime` is the language-runtime tag from the LanguageAdapter
    // that owns this file's extension. Recorded per-annotation so
    // downstream consumers (Phase 2's dispatcher table) can route
    // each operation to the right runtime.
    //
    // Every annotation is of a file an adapter of the scanner claims.
    const runtime = runtime_of(ann.file);
    try w.print("    {{ \"phase\": \"{s}\", \"operation\": \"{s}\", " ++
        "\"file\": \"{s}\", \"runtime\": \"{s}\", \"has_body\": {s}", .{
        @tagName(ann.phase),
        ann.operation,
        ann.file,
        if (ann.zig_in_process) "sidecar" else @tagName(runtime),
        if (ann.binding == .function) "true" else "false",
    });
    try emit_manifest_function(w, ann);

    // Include route match for translate (route) phase annotations.
    if (ann.route_match) |rm| {
        try w.print(", \"route_match\": {{ \"method\": \"{s}\", \"pattern\": \"{s}\"", .{
            @tagName(rm.method), rm.pattern,
        });
        if (rm.query_params.len > 0) {
            try w.writeAll(", \"query_params\": [");
            for (rm.query_params, 0..) |name, qi| {
                if (qi > 0) try w.writeAll(", ");
                try w.print("\"{s}\"", .{name});
            }
            try w.writeAll("]");
        }
        try w.writeAll(" }");
    }
    // Whether a page of the operation held open is sent again (the
    // project file holds the same, `live_operations`).
    if (ann.phase == .translate) try w.print(", \"live\": {}", .{ann.live});

    // The queries the server runs itself for a sidecar operation
    // (one round trip), as the parameters each is given, in terms
    // of the routed message. The server runs them before `route`
    // has run, on parameters it took from the request; the sidecar
    // works out from this list what `route`'s result calls for and
    // refuses the server's rows if the two differ. Absent when the
    // operation takes two round trips.
    const beside = runtime == .sidecar or ann.zig_in_process;
    if (ann.phase == .prefetch and beside and ann.two_trips == null) {
        try emit_manifest_queries(w, ann.prefetch_queries);
    }

    // The names a sidecar handler's prefetch returns its queries
    // under, in the order it makes them: how the sidecar names the
    // row sets it is given, whoever ran the queries.
    if (ann.phase == .prefetch and beside) {
        try w.writeAll(", \"keys\": [");
        for (ann.prefetch_keys, 0..) |key, key_index| {
            if (key_index > 0) try w.writeAll(", ");
            try w.print("{{ \"key\": \"{s}\", \"mode\": \"{s}\" }}", .{
                key.key,
                switch (key.mode) {
                    .query => "query",
                    .query_all => "queryAll",
                },
            });
        }
        try w.writeAll("]");
    }

    if (ann.phase == .worker) try emit_manifest_worker(w, ann, targets);
    if (ann.phase == .cron) try emit_manifest_cron(w, ann);

    // Include statuses for execute (handle) phase annotations.
    if (ann.phase == .execute) {
        for (op_statuses) |os| {
            if (std.mem.eql(u8, os.operation, ann.operation)) {
                try w.writeAll(", \"statuses\": [");
                for (os.statuses, 0..) |s, j| {
                    if (j > 0) try w.writeAll(", ");
                    try w.print("\"{s}\"", .{s});
                }
                try w.writeAll("]");
                break;
            }
        }
    }

    try w.writeAll(" }");
}

/// The name of the function an annotation binds, in its manifest
/// entry, right after `has_body`: the name the adapter imports it by
/// (`Annotation.binding`). Only an annotation that binds a function has
/// one; a skipped handle and a cron have none.
pub fn emit_manifest_function(w: anytype, ann: Annotation) !void {
    assert(binding_emittable(&ann));
    switch (ann.binding) {
        .none, .skipped => {},
        .function => |function| {
            try w.print(", \"function\": \"{s}\"", .{function.name});
        },
        // The build stops on a refusal before it writes the manifest.
        .refused => unreachable,
    }
}

/// A worker in its manifest entry: its timeout, what the server allows
/// a run of it; the operation that runs when it fails; and the
/// operations its body names, in the order it names them (`targets`).
/// The project file holds the same (`worker_timeouts_ms`,
/// `worker_failures`, `worker_operations`).
pub fn emit_manifest_worker(w: anytype, ann: Annotation, targets: []const WorkerTarget) !void {
    assert(ann.phase == .worker);
    try w.print(", \"timeout_ms\": {d}", .{worker_timeout_ms(ann)});
    try w.print(", \"failed\": \"{s}\"", .{ann.failed.?});
    try w.writeAll(", \"operations\": [");
    var count: u32 = 0;
    for (targets) |target| {
        if (target.failure) continue;
        if (!std.mem.eql(u8, target.worker, ann.operation)) continue;
        if (count > 0) try w.writeAll(", ");
        try w.print("\"{s}\"", .{target.operation});
        count += 1;
    }
    try w.writeAll("]");
}

/// A cron's interval in its manifest entry: what the server waits from
/// the end of one run to the start of the next (the project file holds
/// the same, `cron_intervals_ms`).
pub fn emit_manifest_cron(w: anytype, ann: Annotation) !void {
    assert(ann.phase == .cron);
    assert(ann.binding == .none);
    try w.print(", \"every_ms\": {d}", .{ann.every_ms.?});
}

fn emit_server_param(w: anytype, param: ServerParam) !void {
    switch (param) {
        .path_id => try w.writeAll(".{ .source = .id, .field = \"\", .int_val = 0 }"),
        .no_id => try w.writeAll(".{ .source = .no_id, .field = \"\", .int_val = 0 }"),
        .path_param => |name| try w.print(
            ".{{ .source = .path_param, .field = \"{s}\", .int_val = 0 }}",
            .{name},
        ),
        .body_field => |body_field| try w.print(
            ".{{ .source = .body_field, .field = \"{s}\", .int_val = 0, .absent = .{s} }}",
            .{ body_field.field, @tagName(body_field.absent) },
        ),
        .query_param => |query| try w.print(
            ".{{ .source = .query_param, .field = \"{s}\", .int_val = 0, " ++
                ".absent = .{s}, .fallback = \"{}\" }}",
            .{ query.name, @tagName(query.absent), std.zig.fmtEscapes(query.fallback) },
        ),
        .literal_int => |value| try w.print(
            ".{{ .source = .literal_int, .field = \"\", .int_val = {d} }}",
            .{value},
        ),
        .body_json_array => |array| try w.print(
            ".{{ .source = .body_json_array, " ++
                ".field = \"{s}\", .subfield = \"{s}\", .int_val = 0 }}",
            .{ array.field, array.subfield },
        ),
        .now => try w.writeAll(".{ .source = .now, .field = \"\", .int_val = 0 }"),
        .visitor => try w.writeAll(".{ .source = .visitor, .field = \"\", .int_val = 0 }"),
        .user => try w.writeAll(".{ .source = .user, .field = \"\", .int_val = 0 }"),
    }
}

pub fn emit_manifest_queries(w: anytype, queries: []const PrefetchQuery) !void {
    try w.writeAll(", \"queries\": [");
    for (queries, 0..) |query, query_index| {
        if (query_index > 0) try w.writeAll(", ");
        try w.writeAll("{ \"params\": [");
        for (query.params, 0..) |param, param_index| {
            if (param_index > 0) try w.writeAll(", ");
            switch (param.source) {
                .id => try w.writeAll("{ \"source\": \"id\" }"),
                .body_field => try w.print(
                    "{{ \"source\": \"body_field\", \"field\": \"{s}\" }}",
                    .{param.field},
                ),
                .literal_int => try w.print(
                    "{{ \"source\": \"literal_int\", \"value\": {d} }}",
                    .{param.int_val},
                ),
                .body_json_array => try w.print(
                    "{{ \"source\": \"body_json_array\", \"field\": \"{s}\", " ++
                        "\"subfield\": \"{s}\" }}",
                    .{ param.field, param.subfield },
                ),
                .now => try w.writeAll("{ \"source\": \"now\" }"),
                .visitor => try w.writeAll("{ \"source\": \"visitor\" }"),
                .user => try w.writeAll("{ \"source\": \"user\" }"),
            }
        }
        try w.writeAll("] }");
    }
    try w.writeAll("]");
}

/// The project's route table, from the `// match` directives, the winner
/// of two that match one address first (`route_before`). It is the
/// single source of truth for routing in every language.
pub fn emit_routes_section(
    allocator: std.mem.Allocator,
    w: anytype,
    annotations: []const Annotation,
) !void {
    // Collect route entries from translate-phase annotations.
    var routes = std.ArrayList(Annotation).init(allocator);
    defer routes.deinit();

    for (annotations) |ann| {
        if (is_routed(&ann)) try routes.append(ann);
    }

    // Of two that match one address, the one that wins it first
    // (`route_before`); then by name, for one order everywhere.
    const Order = struct {
        fn less_than(_: void, a: Annotation, b: Annotation) bool {
            const order = route_before(a.route_match.?.pattern, b.route_match.?.pattern);
            if (order != .eq) return order == .lt;
            return std.mem.order(u8, a.operation, b.operation) == .lt;
        }
    };
    std.mem.sort(Annotation, routes.items, {}, Order.less_than);

    try routes_head(w, routes.items.len);
    for (routes.items) |route| try route_row(w, route);
    try routes_end(w, routes.items.len);
}

pub fn is_routed(ann: *const Annotation) bool {
    return ann.phase == .translate and ann.route_match != null;
}

pub fn routes_head(w: anytype, count: usize) !void {
    try w.writeAll(
        \\/// The routes, from the handlers' `// match` directives, most specific
        \\/// pattern first. `Route` is the framework's route type for this
        \\/// project's operations. Worker operations have no route.
        \\pub fn routes(comptime Route: type) []const Route {
        \\
    );
    if (count > 0) try w.writeAll("    return &[_]Route{\n");
}

pub fn routes_end(w: anytype, count: usize) !void {
    try w.writeAll(if (count > 0) "    };\n}\n" else "    return &.{};\n}\n");
}

/// A route is data for every language: the method and pattern
/// that select an operation. Which runtime then serves the
/// operation is the dispatch table's business, not the route's.
pub fn route_row(w: anytype, ann: Annotation) !void {
    assert(is_routed(&ann));
    const match = &ann.route_match.?;
    try w.print("        .{{ .operation = .{}, .method = .{s}, " ++
        ".pattern = \"{s}\", .query_params = &.{{", .{
        std.zig.fmtId(ann.operation), @tagName(match.method), match.pattern,
    });
    // As `zig fmt` writes a list: spaces inside the braces once
    // there are two elements. The committed file must pass both
    // the format check and the freshness check.
    const names = match.query_params;
    if (names.len > 1) try w.writeAll(" ");
    for (names, 0..) |name, qi| {
        if (qi > 0) try w.writeAll(", ");
        try w.print("\"{s}\"", .{name});
    }
    if (names.len > 1) try w.writeAll(" ");
    try w.writeAll("} },\n");
}

/// A phase of a native operation as the generated table names it: the
/// file its function is in, as `@import` takes it from the table's
/// directory, and the function's name in that file.
pub const BoundPhase = struct {
    import_path: []const u8,
    name: []const u8,
};

/// A native operation's phases, each the function under its
/// annotation, in whichever file and under whichever name. Null
/// `handle`: the request's `[handle]` has no function under it.
pub const HandlerBinding = struct {
    operation: []const u8,
    route: BoundPhase,
    prefetch: BoundPhase,
    handle: ?BoundPhase,
    render: BoundPhase,
};

/// Where the project file is written, for what it imports.
pub const Folder = struct {
    path: []const u8,
    /// The folder a path that is not absolute begins at, itself absolute:
    /// the one the build runs in. `/` stands for it where there is none,
    /// and is as good while no path climbs above it.
    root: []const u8,
};

/// `path` as it is said from `folder`, as `@import` takes it: with forward
/// slashes. What `std.fs.path.relative` gives, which asks the system for the
/// folder the program runs in.
pub fn path_from(arena: std.mem.Allocator, folder: Folder, path: []const u8) ![]const u8 {
    assert(std.fs.path.isAbsolutePosix(folder.root));
    const resolve = std.fs.path.resolvePosix;
    const from_path = try resolve(arena, &.{ folder.root, folder.path });
    const to_path = try resolve(arena, &.{ folder.root, path });
    var from = std.mem.tokenizeScalar(u8, from_path, '/');
    var to = std.mem.tokenizeScalar(u8, to_path, '/');
    // What both are in.
    while (from.peek()) |name| {
        if (!std.mem.eql(u8, name, to.peek() orelse break)) break;
        _ = from.next();
        _ = to.next();
    }
    var said = std.ArrayList(u8).init(arena);
    while (from.next()) |_| try said.appendSlice("../");
    try said.appendSlice(to.rest());
    // A folder `folder` is in: said with no slash at its end.
    if (std.mem.endsWith(u8, said.items, "/")) said.items.len -= 1;
    return said.items;
}

/// The project's native (Zig) handlers, in registry order: every
/// operation whose phases run natively (an operation's phases share a
/// runtime, the check in `scan`). `out_dir` is the directory the table
/// is written to; import paths are relative to it, as `@import` wants
/// them.
pub fn handler_bindings_collect(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    out_dir: Folder,
) ![]const HandlerBinding {
    var bindings = std.ArrayList(HandlerBinding).init(arena);
    for (registry) |entry| {
        const binding = try handler_binding(arena, annotations, targets, out_dir, entry.name);
        try bindings.append(binding orelse continue);
    }
    return bindings.items;
}

/// Whether an operation runs in the server. One with no annotation does not.
pub fn is_native(annotations: []const Annotation, name: []const u8) bool {
    const first = annotation_find(annotations, name, null) orelse return false;
    // Every annotation came through the walk, from a file an
    // adapter claims.
    return runtime_of(first.file) == .native and !first.zig_in_process;
}

/// Null: an operation that does not run natively.
pub fn handler_binding(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    targets: []const WorkerTarget,
    out_dir: Folder,
    name: []const u8,
) !?HandlerBinding {
    if (!is_native(annotations, name)) return null;

    // A native operation is a request: a `[worker]` and a `[cron]`
    // in a Zig file are refused (`phases_check`, `cron_check`), and
    // so is a worker that names one (`worker_targets_check`).
    const kind = operation_kind(annotations, targets, name);
    assert(kind == .request);
    const route = try handler_phase_bound(arena, annotations, name, .translate, out_dir);
    const prefetch = try handler_phase_bound(arena, annotations, name, .prefetch, out_dir);
    const handle = try handler_phase_bound(arena, annotations, name, .execute, out_dir);
    const render = try handler_phase_bound(arena, annotations, name, .render, out_dir);
    // A request's route, prefetch and render are functions; only its
    // handle may have none (`phase_need`).
    assert(route != null);
    assert(prefetch != null);
    assert(render != null);
    return .{
        .operation = name,
        .route = route.?,
        .prefetch = prefetch.?,
        .handle = handle,
        .render = render.?,
    };
}

/// The function under `phase` of a native request, as the table names
/// it. Null: a `[handle]` with no function under it.
pub fn handler_phase_bound(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    operation: []const u8,
    phase: Phase,
    out_dir: Folder,
) !?BoundPhase {
    // A request has each of its four phases once (`phases_check`,
    // `duplicate_check`): the build stops before it writes a table.
    const found: Annotation = for (annotations) |ann| {
        if (ann.phase == phase and std.mem.eql(u8, ann.operation, operation)) break ann;
    } else unreachable;
    const bound = switch (found.binding) {
        .function => |function| function,
        .skipped => {
            assert(phase == .execute);
            return null;
        },
        // Only a `[cron]` binds none; the build stops on a refusal
        // before it writes a table.
        .none, .refused => unreachable,
    };
    assert(bound.name.len > 0);

    const relative = try path_from(arena, out_dir, found.file);
    assert(std.mem.endsWith(u8, relative, ".zig"));
    return .{ .import_path = relative, .name = bound.name };
}

/// What an operation is, by its annotations and the workers that name
/// it: a request is routed, read, written and rendered; a worker is one
/// function, run for a dispatch; a cron runs on its schedule, reads and
/// writes; a submitted operation is read and written for a worker's run
/// (the one the worker names, or its `// failed` one), which the
/// framework submits, and nothing routes or renders it.
pub const OperationKind = enum { request, worker, cron, submitted };

/// An operation with a `[cron]` is a cron; one with a `[worker]` (and
/// no `[cron]`) a worker. Any other is a request when it has a
/// `[route]`, and submitted when it has none and a worker names it
/// (`targets`). A request a worker names stays a request: it is routed
/// and rendered for its own requests, and also submitted for a run.
pub fn operation_kind(
    annotations: []const Annotation,
    targets: []const WorkerTarget,
    operation: []const u8,
) OperationKind {
    assert(operation.len > 0);
    var worker = false;
    var routed = false;
    for (annotations) |ann| {
        if (!std.mem.eql(u8, ann.operation, operation)) continue;
        switch (ann.phase) {
            .cron => return .cron,
            .worker => worker = true,
            .translate => routed = true,
            .prefetch, .execute, .render => {},
        }
    }
    if (worker) return .worker;
    if (routed) return .request;
    if (worker_target_find(targets, operation) != null) return .submitted;
    return .request;
}

/// The first of `targets` that names `operation`, as a call or as a
/// `// failed`: the worker an error about the operation names.
pub fn worker_target_find(targets: []const WorkerTarget, operation: []const u8) ?WorkerTarget {
    assert(operation.len > 0);
    for (targets) |target| {
        assert(target.worker.len > 0);
        if (std.mem.eql(u8, target.operation, operation)) return target;
    }
    return null;
}

/// The table `dte/handler_dispatch.zig` derives dispatch from:
/// for each native operation, its four phases by the functions under
/// their annotations. Zig requires string literals for `@import`, so
/// this is the one part of dispatch that cannot be derived.
pub fn emit_handlers(w: anytype, bindings: []const HandlerBinding) !void {
    try handlers_head(w, bindings.len);
    for (bindings) |binding| try handler_row(w, binding);
    if (bindings.len > 0) try w.writeAll(table_end);
}

pub fn handlers_head(w: anytype, count: usize) !void {
    try w.writeAll(
        \\/// The project's native (Zig) handlers, by operation: each phase is the
        \\/// function under its annotation. An operation that is not here runs in
        \\/// the sidecar. The framework derives dispatch from this table.
        \\
    );
    // As `zig fmt` writes an empty struct.
    if (count == 0) return w.writeAll("pub const handlers = struct {};\n");
    try w.writeAll("pub const handlers = struct {\n");
}

pub fn handler_row(w: anytype, binding: HandlerBinding) !void {
    try w.print("    pub const {} = struct {{\n", .{std.zig.fmtId(binding.operation)});
    try emit_handler_phase(w, "route", binding.route);
    try emit_handler_phase(w, "prefetch", binding.prefetch);
    if (binding.handle) |handle| {
        try emit_handler_phase(w, "handle", handle);
    } else {
        // No function: the framework answers `ok` and writes
        // nothing (`handler.handle_skipped`).
        try w.writeAll("        pub const handle = null;\n");
    }
    try emit_handler_phase(w, "render", binding.render);
    try w.writeAll("    };\n");
}

pub fn emit_handler_phase(w: anytype, phase: []const u8, bound: BoundPhase) !void {
    try w.print(
        "        pub const {s} = @import(\"{s}\").{s};\n",
        .{ phase, bound.import_path, bound.name },
    );
}

const build_digest_domain = "framework build digest 1\n";

/// The digest of a build: the first 16 bytes (big-endian) of SHA-256
/// over the domain, then each text after its length (u64, little-
/// endian), the project file's text and the manifest's, as hashed
/// before the digest is written into either. A sidecar states in READY
/// the digest of the build its table was generated in, and the server
/// refuses another build's.
pub fn build_digest(project_text: []const u8, manifest: []const u8) u128 {
    assert(project_text.len > 0);
    assert(std.mem.startsWith(u8, manifest, "{\n"));
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(build_digest_domain);
    for ([_][]const u8{ project_text, manifest }) |text| {
        var length: [8]u8 = undefined;
        std.mem.writeInt(u64, &length, @intCast(text.len), .little);
        hasher.update(&length);
        hasher.update(text);
    }
    var hash: [32]u8 = undefined;
    hasher.final(&hash);
    return std.mem.readInt(u128, hash[0..16], .big);
}

/// The digest of what `dev`'s server is compiled from: the project file's
/// text alone. The server reads no manifest, so what only that says, a bound
/// function's name or an action's file, compiles none.
pub fn server_digest(project_text: []const u8) u128 {
    return build_digest(project_text, "{\n}\n");
}

/// The end of the project file, after its text: the build's digest.
/// As `zig fmt` would write it (the test of `project_zig_text`).
pub fn project_zig_digest_write(w: anytype, digest: u128) !void {
    try w.writeAll(
        \\
        \\/// The digest of this build: of this file's text above this comment
        \\/// and of the manifest written with it, as the scanner computed it.
        \\/// A sidecar states in READY the digest of the build its table was
        \\/// generated in, and the server refuses a sidecar of another build.
        \\
    );
    try w.print("pub const build_digest: u128 = 0x{x:0>32};\n", .{digest});
}

/// The manifest file: its text with the build's digest on the second
/// line, first of the object's fields, where the adapter's codegen
/// reads it.
pub fn manifest_file_text(
    arena: std.mem.Allocator,
    manifest: []const u8,
    digest: u128,
) ![]const u8 {
    assert(std.mem.startsWith(u8, manifest, "{\n"));
    return std.fmt.allocPrint(arena, "{{\n  \"build_digest\": \"{x:0>32}\",\n{s}", .{
        digest,
        manifest[2..],
    });
}

/// The project file's text, as `zig fmt` would write it: the file is
/// committed, and `zig fmt --check` reads every file of a repository
/// (a test renders it with `std.zig.Ast` and compares). `out_dir` is the
/// directory it is written to, for the native handlers' imports.
pub fn project_zig_text(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    statuses: []const []const u8,
    body_max: ?u32,
    out_dir: Folder,
) ![]const u8 {
    if (body_max) |limit| assert(body_max_emittable(limit));
    var buf = std.ArrayList(u8).init(arena);
    const w = buf.writer();

    try project_head(w, body_max);
    try emit_operations_section(w, registry, statuses);
    try w.writeAll("\n");
    try emit_routes_section(arena, w, annotations);
    try w.writeAll("\n");
    try emit_prefetch_section(w, annotations, registry);
    try w.writeAll("\n");
    try emit_worker_timeouts_section(w, annotations, registry);
    try w.writeAll("\n");
    try emit_worker_failures_section(w, annotations, registry);
    try w.writeAll("\n");
    try emit_worker_operations_section(w, registry, targets);
    try w.writeAll("\n");
    try emit_cron_intervals_section(w, annotations, registry);
    try w.writeAll("\n");
    try emit_live_section(w, annotations, registry);
    try w.writeAll("\n");
    try emit_prefetch_keys_section(w, annotations, registry);
    try w.writeAll("\n");
    try emit_handlers(
        w,
        try handler_bindings_collect(arena, annotations, registry, targets, out_dir),
    );
    return buf.items;
}

pub fn project_head(w: anytype, body_max: ?u32) !void {
    try w.writeAll(
        \\// Auto-generated by annotation scanner — do not edit.
        \\//
        \\// This project as its server is compiled with it: operations,
        \\// statuses, routes, the queries the server runs itself, the
        \\// workers' timeouts, failure operations and the operations they
        \\// name, the crons' intervals, the live operations, and the native
        \\// handlers. The framework supplies the table types.
        \\
        \\const std = @import("std");
        \\
        \\
    );
    if (body_max) |limit| {
        // One number for both: the body of a request to a sidecar
        // handler is its message's on one trip (`src/app.zig`).
        try w.print(
            \\/// `body_max` in `.framework`: the most bytes of a request's body,
            \\/// and of the data `route` returns, as JSON.
            \\pub const request_body_max = {d};
            \\pub const body_max = {d};
            \\
            \\
        , .{ limit, limit });
    }
}

/// The end of a table, and of any list of the project file.
pub const table_end = "};\n";

/// Each worker's timeout, in milliseconds: its directive's. One entry
/// per operation value, as the prefetch table; null for an operation
/// that is not a worker, or a value no operation has.
pub fn emit_worker_timeouts_section(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
) !void {
    assert(registry.len > 0);
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try worker_timeouts_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try worker_timeouts_unused(w, value);
            continue;
        }
        try worker_timeouts_row(w, annotations, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
}

pub fn worker_timeouts_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// Each worker's timeout in milliseconds: how long the server waits
        \\/// for a run of it to answer. Its `// timeout` directive's. Indexed
        \\/// by operation value. Null: not a worker.
        \\
    );
    try w.print("pub const worker_timeouts_ms = [{d}]?u32{{\n", .{value_count});
}

pub fn worker_timeouts_unused(w: anytype, value: usize) !void {
    try w.print("    null, // unused value {d}\n", .{value});
}

pub fn worker_timeouts_row(
    w: anytype,
    annotations: []const Annotation,
    entry: OperationEntry,
) !void {
    if (!entry.worker) {
        // Not `null, // .name`, which is how the prefetch table
        // marks an operation of two round trips.
        try w.print("    null, // not a worker: .{s}\n", .{entry.name});
        return;
    }
    const worker = for (annotations) |ann| {
        if (ann.phase == .worker and std.mem.eql(u8, ann.operation, entry.name)) break ann;
    } else unreachable; // `registry_derive_mutations` found it.
    try w.print("    {d}, // .{s}\n", .{ worker_timeout_ms(worker), entry.name });
}

/// Each worker's failure operation: its `// failed` directive's, the
/// operation the framework submits when a run of the worker fails. One
/// entry per operation value, as the worker timeouts; null for an
/// operation that is not a worker, or a value no operation has.
pub fn emit_worker_failures_section(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
) !void {
    assert(registry.len > 0);
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try worker_failures_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try worker_failures_unused(w, value);
            continue;
        }
        try worker_failures_row(w, annotations, registry, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
}

pub fn worker_failures_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// Each worker's failure operation: its `// failed` directive's, the
        \\/// operation the framework submits when a run of it fails. Indexed
        \\/// by operation value. Null: not a worker.
        \\
    );
    try w.print("pub const worker_failures = [{d}]?Operation{{\n", .{value_count});
}

pub fn worker_failures_unused(w: anytype, value: usize) !void {
    try w.print("    null, // unused value {d}\n", .{value});
}

pub fn worker_failures_row(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
    entry: OperationEntry,
) !void {
    if (!entry.worker) {
        try w.print("    null, // not a worker: .{s}\n", .{entry.name});
        return;
    }
    const worker = for (annotations) |ann| {
        if (ann.phase == .worker and std.mem.eql(u8, ann.operation, entry.name)) break ann;
    } else unreachable; // `registry_derive_mutations` found it.
    const failure = worker.failed.?;
    // An operation of the scan (`worker_targets_check`), so of the
    // registry (`registry_assign`), and submitted.
    const failure_entry = for (registry) |candidate| {
        if (std.mem.eql(u8, candidate.name, failure)) break candidate;
    } else unreachable;
    assert(failure_entry.submitted);
    assert(!failure_entry.worker);
    try w.print("    .{}, // .{s}\n", .{ std.zig.fmtId(failure), entry.name });
}

/// The operations each worker's body names (`action.<name>(`), in
/// operation value order: the ones a run of it may submit. One entry
/// per operation value, as the worker failures; empty for an operation
/// that is not a worker, a worker that names none, or a value no
/// operation has.
pub fn emit_worker_operations_section(
    w: anytype,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
) !void {
    assert(registry.len > 0);
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try worker_operations_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try worker_operations_unused(w, value);
            continue;
        }
        try worker_operations_row(w, registry, targets, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
}

pub fn worker_operations_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// The operations each worker's body names, `action.<name>(`, in
        \\/// operation value order: the ones a run of it may submit. Indexed
        \\/// by operation value. Empty: not a worker.
        \\
    );
    try w.print("pub const worker_operations = [{d}][]const Operation{{\n", .{value_count});
}

pub fn worker_operations_unused(w: anytype, value: usize) !void {
    try w.print("    &.{{}}, // unused value {d}\n", .{value});
}

pub fn worker_operations_row(
    w: anytype,
    registry: []const OperationEntry,
    targets: []const WorkerTarget,
    entry: OperationEntry,
) !void {
    if (!entry.worker) {
        try w.print("    &.{{}}, // not a worker: .{s}\n", .{entry.name});
        return;
    }
    // Read once: the targets are of every worker, and looking through
    // them for each action of the registry took seconds at the
    // project's limits.
    var names_buffer: [limits.worker_operations_max][]const u8 = undefined;
    const names = worker_operations_names(entry.name, targets, &names_buffer);
    // As `zig fmt` writes it: no spaces inside the braces of none or
    // one, a space inside those of several.
    const padding = if (names.len > 1) " " else "";
    try w.print("    &.{{{s}", .{padding});
    // In value order: the registry's.
    var written: u32 = 0;
    for (registry) |named| {
        if (!string_in(names, named.name)) continue;
        assert(named.submitted);
        assert(!named.worker);
        const separator = if (written == 0) "" else ", ";
        try w.print("{s}.{}", .{ separator, std.zig.fmtId(named.name) });
        written += 1;
    }
    assert(written == names.len);
    try w.print("{s}}}, // .{s}\n", .{ padding, entry.name });
}

/// The operations `worker`'s body names, in `buffer`: `worker_targets`
/// holds each once per worker, and at most as many as a worker may name
/// (`annotation_size.workers_check`).
fn worker_operations_names(
    worker: []const u8,
    targets: []const WorkerTarget,
    buffer: *[limits.worker_operations_max][]const u8,
) []const []const u8 {
    var count: u32 = 0;
    for (targets) |target| {
        if (target.failure) continue;
        if (!std.mem.eql(u8, target.worker, worker)) continue;
        buffer[count] = target.operation;
        count += 1;
    }
    return buffer[0..count];
}

fn string_in(list: []const []const u8, string: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, string)) return true;
    }
    return false;
}

/// Each cron's interval, in milliseconds: its `// every` directive's.
/// One entry per operation value, as the worker timeouts; null for an
/// operation that is not a cron, or a value no operation has. The table
/// is the one statement of which operations are crons: the server's
/// build derives its schedule from it (`src/app.zig`).
pub fn emit_cron_intervals_section(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
) !void {
    assert(registry.len > 0);
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try cron_intervals_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try cron_intervals_unused(w, value);
            continue;
        }
        try cron_intervals_row(w, annotations, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
}

pub fn cron_intervals_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// Each cron's interval in milliseconds: its `// every` directive's,
        \\/// from the end of one run to the start of the next. Indexed by
        \\/// operation value. Null: not a cron.
        \\
    );
    try w.print("pub const cron_intervals_ms = [{d}]?u32{{\n", .{value_count});
}

pub fn cron_intervals_unused(w: anytype, value: usize) !void {
    try w.print("    null, // unused value {d}\n", .{value});
}

pub fn cron_intervals_row(
    w: anytype,
    annotations: []const Annotation,
    entry: OperationEntry,
) !void {
    const cron: Annotation = for (annotations) |ann| {
        if (ann.phase == .cron and std.mem.eql(u8, ann.operation, entry.name)) break ann;
    } else {
        try w.print("    null, // not a cron: .{s}\n", .{entry.name});
        return;
    };
    assert(!entry.worker); // `cron_check` refused a [worker] on a cron.
    try w.print("    {d}, // .{s}\n", .{ cron.every_ms.?, entry.name });
}

/// Written only where it is so: a project with no file of its own has a
/// server with no store, and nothing to say about it (`src/app.zig`).
const uses_pack_text =
    \\
    \\/// The project packs files, or shows them: its server has a store.
    \\pub const uses_pack = true;
    \\
;

/// Its start is then told how long a deleted file's bytes stay.
const uses_pack_delete_text =
    \\
    \\/// A handle of the project deletes files (`packDelete`): its start is
    \\/// told how long their bytes are kept (`--pack-delete-days`).
    \\pub const uses_pack_delete = true;
    \\
;

/// What the project file says about files.
pub fn pack_text(uses_pack: bool, uses_pack_delete: bool) []const u8 {
    if (uses_pack_delete) assert(uses_pack);
    if (uses_pack_delete) return uses_pack_text ++ uses_pack_delete_text;
    return if (uses_pack) uses_pack_text else "";
}

/// Whether each operation is live: its `[route]` has `// live`. One
/// entry per operation value, as the crons' intervals; false for an
/// operation that is not live, or a value no operation has. The table
/// is the one statement of which operations are live: the server reads
/// it (`src/app.zig`), and `live_check` refused every live route that
/// is not a read's GET with a page.
pub fn emit_live_section(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
) !void {
    assert(registry.len > 0);
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try live_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try live_unused(w, value);
            continue;
        }
        try live_row(w, annotations, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
}

pub fn live_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// Whether each operation is live: its `[route]` has `// live`, and a
        \\/// page of it that a browser holds open is sent again when a table
        \\/// it read is written. Indexed by operation value.
        \\
    );
    try w.print("pub const live_operations = [{d}]bool{{\n", .{value_count});
}

pub fn live_unused(w: anytype, value: usize) !void {
    try w.print("    false, // unused value {d}\n", .{value});
}

pub fn live_row(
    w: anytype,
    annotations: []const Annotation,
    entry: OperationEntry,
) !void {
    const live = for (annotations) |ann| {
        if (ann.phase == .translate and std.mem.eql(u8, ann.operation, entry.name)) {
            break ann.live;
        }
    } else false;
    // `live_check` refused a live worker or mutation.
    if (live) assert(!entry.worker);
    if (live) assert(!entry.mutation);
    try w.print("    {}, // .{s}\n", .{ live, entry.name });
}

/// The names each sidecar operation's prefetch returns its queries
/// under, in the order it makes them: the names its handlers give the
/// row sets of a handle_render CALL, one per row set, whoever ran the
/// queries. The manifest's `keys` (the sidecar's `prefetchKeyMap`), from
/// the same `prefetch_keys`, so the two cannot disagree. The server does
/// not run a query by it; its CALL text names a CALL's rows by it
/// (`src/call_text.zig`). One entry per operation value, as the live
/// table; empty for an operation with no queries, a native handler's,
/// or a value no operation has.
pub fn emit_prefetch_keys_section(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
) !void {
    assert(registry.len > 0);
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try prefetch_keys_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try prefetch_keys_unused(w, value);
            continue;
        }
        try prefetch_keys_row(w, annotations, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
}

pub fn prefetch_keys_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// The names each operation's prefetch returns its queries under, in
        \\/// the order it makes them: the names its handlers give the row sets
        \\/// of a CALL. Indexed by operation value.
        \\
    );
    try w.print("pub const prefetch_keys = [{d}][]const []const u8{{\n", .{value_count});
}

pub fn prefetch_keys_unused(w: anytype, value: usize) !void {
    try w.print("    &.{{}}, // unused value {d}\n", .{value});
}

pub fn prefetch_keys_row(
    w: anytype,
    annotations: []const Annotation,
    entry: OperationEntry,
) !void {
    const keys: []const PrefetchKey = for (annotations) |ann| {
        if (ann.phase == .prefetch and std.mem.eql(u8, ann.operation, entry.name)) {
            break ann.prefetch_keys;
        }
    } else &.{};
    // As `zig fmt` writes it: no spaces inside the braces of none or
    // one, a space inside those of several.
    const padding = if (keys.len > 1) " " else "";
    try w.print("    &.{{{s}", .{padding});
    for (keys, 0..) |key, index| {
        assert(key.key.len > 0);
        try w.print("{s}\"{}\"", .{
            if (index == 0) "" else ", ",
            std.zig.fmtEscapes(key.key),
        });
    }
    try w.print("{s}}}, // .{s}\n", .{ padding, entry.name });
}

/// The queries the server runs itself before a sidecar handler, so that
/// the request takes one round trip. One entry per operation value;
/// null means two round trips (or a native handler, which prefetches
/// for itself).
fn emit_prefetch_section(
    w: anytype,
    annotations: []const Annotation,
    registry: []const OperationEntry,
) !void {
    assert(registry.len > 0);

    // Emit specs indexed by operation VALUE. Values may have gaps (a
    // registry never reuses one), so the table is as long as the
    // highest value and unused values are null. The registry is sorted
    // by value.
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;

    try prefetch_specs_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try prefetch_specs_unused(w, value);
            continue;
        }
        try prefetch_specs_row(w, annotations, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(prefetch_specs_end);
}

pub fn prefetch_specs_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\/// What the server may run itself before a sidecar handler, so that
        \\/// the request takes one round trip: the SQL of the handler's
        \\/// [prefetch], and where each parameter is found in the request.
        \\/// Indexed by operation value. Null: two round trips, or a native
        \\/// handler. `PrefetchSpec` is the framework's type.
        \\
    );
    try w.print(
        "pub fn prefetch_specs(comptime PrefetchSpec: type) [{d}]?PrefetchSpec {{\n",
        .{value_count},
    );
    try w.writeAll("    return .{\n");
}

pub fn prefetch_specs_unused(w: anytype, value: usize) !void {
    try w.print("        null, // unused value {d}\n", .{value});
}

pub fn prefetch_specs_row(
    w: anytype,
    annotations: []const Annotation,
    entry: OperationEntry,
) !void {
    if (std.mem.eql(u8, entry.name, registry_name_root)) {
        try w.print("        null, // .root\n", .{});
        return;
    }

    const name = entry.name;
    // A native handler prefetches for itself, in the server.
    const native = for (annotations) |ann| {
        if (ann.phase != .execute or ann.zig_in_process) continue;
        if (!std.mem.eql(u8, ann.operation, name)) continue;
        break std.mem.endsWith(u8, ann.file, ".zig");
    } else false;
    if (native) {
        try w.print("        null, // .{s} — native\n", .{name});
        return;
    }
    const prefetch_ann: ?Annotation = for (annotations) |ann| {
        if (ann.phase == .prefetch and std.mem.eql(u8, ann.operation, name)) break ann;
    } else null;

    if (prefetch_ann) |ann| {
        if (ann.two_trips != null) {
            // Extraction failed — use 2-RT.
            try w.print("        null, // .{s} — 2-RT\n", .{name});
            return;
        }
        if (ann.prefetch_queries.len == 0) {
            // No SQL queries — 1-RT with no prefetch (handle_render only).
            try w.print("        .{{ .queries = &.{{}} }}, // .{s} — no SQL\n", .{name});
            return;
        }

        // Emit the spec.
        try w.print("        .{{ .queries = &.{{\n", .{});
        assert(ann.prefetch_server_queries.len == ann.prefetch_queries.len);
        for (ann.prefetch_queries, ann.prefetch_server_queries) |q, server_params| {
            try w.print("            .{{\n", .{});
            // The SQL as the SDK sends it, written as Zig writes
            // a string: a template's line breaks, a quote.
            try w.print("                .sql = \"{}\",\n", .{std.zig.fmtEscapes(q.sql)});
            try w.print("                .mode = .{s},\n", .{@tagName(q.mode)});

            // Params, as the server takes them from the request. As
            // `zig fmt` writes a list, as the routes' query params
            // are: spaces inside the braces once there are two.
            try w.writeAll("                .params = &.{");
            if (server_params.len > 1) try w.writeAll(" ");
            for (server_params, 0..) |p, pi| {
                if (pi > 0) try w.writeAll(", ");
                try emit_server_param(w, p);
            }
            if (server_params.len > 1) try w.writeAll(" ");
            try w.writeAll("},\n");

            try w.print("                .key = \"{s}\",\n", .{q.key});
            try w.print("            }},\n", .{});
        }
        try w.print("        }} }}, // .{s}\n", .{name});
    } else {
        // No prefetch annotation — some operations have none (e.g., logout).
        // Emit a spec with no queries (framework skips prefetch).
        try w.print("        .{{ .queries = &.{{}} }}, // .{s} — no prefetch\n", .{name});
    }
}

pub const prefetch_specs_end = "    };\n}\n";

/// The table of each operation's statuses in the project file
/// (`operation_statuses`): the literals its `[handle]`'s returns name, and
/// `ok`. The server holds a sidecar's answer to it, and the manifest gives
/// the sidecar the same lists. One entry per operation value, in order; empty for an
/// operation with no `[handle]` (a worker, or one no handler serves any
/// more), whose answer the server never takes.
pub fn operation_statuses_text(
    arena: std.mem.Allocator,
    op_statuses: []const OperationStatuses,
    registry: []const OperationEntry,
) ![]const u8 {
    assert(registry.len > 0);
    var text = std.ArrayList(u8).init(arena);
    const w = text.writer();
    const value_count: usize = @as(usize, registry[registry.len - 1].value) + 1;
    try operation_statuses_head(w, value_count);
    var registry_next: usize = 0;
    for (0..value_count) |value| {
        // Sorted by value, no value twice (`registry_parse`).
        if (registry[registry_next].value != value) {
            try operation_statuses_unused(w, value);
            continue;
        }
        try operation_statuses_row(w, op_statuses, registry[registry_next]);
        registry_next += 1;
    }
    assert(registry_next == registry.len);
    try w.writeAll(table_end);
    return text.items;
}

pub fn operation_statuses_head(w: anytype, value_count: usize) !void {
    try w.writeAll(
        \\
        \\/// The statuses each operation's handle may return: those the build
        \\/// read in it, and `ok`. Indexed by operation value.
        \\
    );
    try w.print("pub const operation_statuses = [{d}][]const Status{{\n", .{value_count});
}

pub fn operation_statuses_unused(w: anytype, value: usize) !void {
    try w.print("    &.{{}}, // unused value {d}\n", .{value});
}

pub fn operation_statuses_row(
    w: anytype,
    op_statuses: []const OperationStatuses,
    entry: OperationEntry,
) !void {
    const statuses: []const []const u8 = for (op_statuses) |operation| {
        if (std.mem.eql(u8, operation.operation, entry.name)) break operation.statuses;
    } else &.{};
    // As `zig fmt` writes it: no spaces inside the braces of none or
    // one, a space inside those of several.
    const padding = if (statuses.len > 1) " " else "";
    try w.print("    &.{{{s}", .{padding});
    for (statuses, 0..) |status, index| {
        assert(status.len > 0);
        try w.print("{s}.{}", .{ if (index == 0) "" else ", ", std.zig.fmtId(status) });
    }
    try w.print("{s}}}, // .{s}\n", .{ padding, entry.name });
}
