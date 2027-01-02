//! Between the scan's lists and the facts of a compile
//! (`packages/compiler/src/compile_facts.zig`): what the scan knows of a
//! project once every check passed is made into facts (`project_of_scan`),
//! and the lists its emitters take are made of facts again
//! (`scan_of_project`, `packages/compiler/src/compile_take.zig`). `round`
//! takes a project through both and through the facts' stored form, so a
//! generated file holds nothing that the facts do not say: what they lack
//! is missing from it, and `ci -- scan` sees it.
//!
//! Only what the scan holds after its checks is here. It keeps no place of
//! a query, a key, a `// query`, a `// timeout`, a `// every`, a `// live`
//! or a hint, so such a fact has the place of what it is under. And these
//! are no facts yet: the SQL of a handle, of a worker and of a prefetch of
//! two trips, a handle's dispatches, asserts, imports, and of a status
//! whether it refuses and what was written before it.
//!
//! Two emitters read source besides: `annotation_rust_glue.zig`, which
//! reads the structs of a Rust file, and `annotation_client.write`, whose
//! list of writes has each one's SQL.

const std = @import("std");
const assert = std.debug.assert;

const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const compile_emit = @import("compile").emit;
const facts = @import("compile").facts;
const take = @import("compile").take;
const scanner = @import("annotation_scanner.zig");
const zig_phases = @import("annotation_zig_phases.zig");

const Annotation = scanner.Annotation;
const CodeRecord = scanner.CodeRecord;
const Fact = facts.Fact;
const FileRecord = scanner.FileRecord;
const OperationStatuses = scanner.OperationStatuses;
const ParamSpec = scanner.ParamSpec;
const Phase = scanner.Phase;
const PrefetchKey = body_checks.PrefetchKey;
const PrefetchQuery = scanner.PrefetchQuery;
const ServerParam = scanner.ServerParam;
const Span = diagnostic.Span;
const RouteTrace = scanner.RouteTrace;
const RouteValue = scanner.RouteValue;
const WorkerTarget = scanner.WorkerTarget;

/// What a project is made of again, in the compiler's own application too.
pub const Read = take.Read;
pub const Scan = take.Scan;
pub const Source = take.Source;
pub const scan_of_project = take.scan_of_project;

/// Read of each annotation's code what the emitters ask of it.
/// `annotations` were refused nothing.
pub fn reads_make(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    codes: []const CodeRecord,
) error{OutOfMemory}![]const Read {
    const reads = try arena.alloc(Read, annotations.len);
    for (annotations, reads, 0..) |*ann, *read, index| {
        read.* = .{ .may_write = false, .asynchronous = false, .context_type = null };
        const code = codes[ann.file_index];
        assert(std.mem.eql(u8, code.path, ann.file));
        if (ann.phase == .execute) {
            const own = annotations[index..][0..1];
            read.may_write = scanner.operation_may_write(own, codes, ann.operation);
        }
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped => continue,
            .refused => unreachable,
        };
        switch (diagnostic.Language.of_path(ann.file)) {
            .typescript => {
                const header = function.header.text(code.code);
                read.asynchronous = body_checks.declaration_async(header, "//");
            },
            .zig => {
                // No other is given a context of its own type (`unasked`,
                // `annotation_placement.zig`).
                if (!ann.zig_in_process) continue;
                switch (ann.phase) {
                    .prefetch, .execute, .render => {},
                    .translate, .worker, .cron => continue,
                }
                read.context_type = try zig_phases.context_type(arena, code.code, ann);
            },
            .rust => {},
        }
    }
    return reads;
}

/// The same statuses with the place where its `[handle]` names each. One
/// that no body names, the `ok` the build adds, has its annotation's.
pub fn statuses_place(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    codes: []const CodeRecord,
    op_statuses: []const OperationStatuses,
) error{OutOfMemory}![]const OperationStatuses {
    const placed = try arena.alloc(OperationStatuses, op_statuses.len);
    for (op_statuses, placed) |operation, *to| {
        const handle = for (annotations) |ann| {
            if (ann.phase != .execute) continue;
            if (std.mem.eql(u8, ann.operation, operation.operation)) break ann;
        } else unreachable; // A status is read from a [handle].
        const places = try arena.alloc(Span, operation.statuses.len);
        for (operation.statuses, places) |status, *place| {
            const returned = if (handle.binding == .function)
                scanner.status_returned(handle, codes[handle.file_index].code, status)
            else
                null;
            place.* = if (returned) |related| related.span else handle.span;
        }
        to.* = .{
            .operation = operation.operation,
            .statuses = operation.statuses,
            .places = places,
        };
    }
    return placed;
}

/// Each file that code was read of, which the scan's files begin with.
fn sources_make(
    arena: std.mem.Allocator,
    codes: []const CodeRecord,
    files: []const FileRecord,
) error{OutOfMemory}![]const Source {
    assert(codes.len <= files.len);
    const sources = try arena.alloc(Source, codes.len);
    for (codes, files[0..codes.len], sources) |code, file, *source| {
        assert(std.mem.eql(u8, code.path, file.path));
        assert(code.code.len == file.content.len);
        const count = std.mem.count(u8, file.content, "\n") + 1;
        const lines = try arena.alloc(Source.LineAt, count);
        lines[0] = .{ .at = 0, .line = 1 };
        var line: u32 = 1;
        for (file.content, 0..) |byte, at| {
            if (byte != '\n') continue;
            lines[line] = .{ .at = @intCast(at + 1), .line = line + 1 };
            line += 1;
        }
        assert(line == count);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(file.content, &digest, .{});
        source.* = .{
            .path = file.path,
            .bytes = @intCast(file.content.len),
            .text_hash = std.mem.readInt(u128, digest[0..16], .big),
            .lines = lines,
        };
    }
    return sources;
}

/// What makes both texts in place of the emitters (`compile_way.zig`).
/// Null: it did not, and has said why; the emitters make both.
pub const TextsMaker = struct {
    context: *anyopaque,
    make: *const fn (
        context: *anyopaque,
        arena: std.mem.Allocator,
        given: *const Given,
    ) anyerror!?compile_emit.Texts,
    /// Told both, whoever made them: they become the project's files.
    made: ?*const fn (context: *anyopaque, texts: *const compile_emit.Texts) void = null,

    pub const Given = struct {
        /// Refused nothing.
        scan: *const Scan,
        /// The files of `scan.sources`, in their order.
        files: []const FileRecord,
        /// The registry, as this scan left it on the disk.
        operations_path: []const u8,
        /// Where both are written.
        out_dir: []const u8,
    };
};

/// What `scan` holds once every check passed.
pub const Held = struct {
    annotations: []const Annotation,
    codes: []const CodeRecord,
    /// The files `codes` is of, and any read after them.
    files: []const FileRecord,
    targets: []const WorkerTarget,
    statuses: []const OperationStatuses,
    registry: []const scanner.OperationEntry,
    options: facts.Options,
};

/// The same with what an emitter would read of the code, read.
pub fn scan_make(arena: std.mem.Allocator, held: *const Held) error{OutOfMemory}!Scan {
    const registry = try arena.alloc(facts.Numbered, held.registry.len);
    for (held.registry, registry) |entry, *numbered| {
        numbered.* = .{ .name = entry.name, .value = entry.value };
    }
    return .{
        .sources = try sources_make(arena, held.codes, held.files),
        .annotations = held.annotations,
        .reads = try reads_make(arena, held.annotations, held.codes),
        .targets = held.targets,
        .statuses = try statuses_place(arena, held.annotations, held.codes, held.statuses),
        .registry = registry,
        .options = held.options,
    };
}

/// The project as it comes back from its facts' stored form. `file_refused`
/// is the one with a text that the form cannot hold.
pub fn round(
    arena: std.mem.Allocator,
    scan: *const Scan,
    file_refused: *[]const u8,
) error{ OutOfMemory, TextNotUtf8 }!Scan {
    const made = try project_of_scan(arena, scan);
    const files = try arena.alloc(facts.File, made.files.len);
    for (made.files, files) |*file, *back| {
        var text = std.ArrayList(u8).init(arena);
        facts.json_write(file, text.writer()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // No file we know of comes here. A file is UTF-8 or was refused. Of
            // what a string of it makes with escapes, SQL is refused too
            // (`annotation_native_sql.zig`), and a route's fallback is not
            // followed (`annotation_zig_plan.zig`). But that is every place, in
            // three languages, where a string reaches a fact: one we missed is
            // said to the developer, and does not crash their build.
            error.TextNotUtf8 => {
                file_refused.* = file.path;
                return error.TextNotUtf8;
            },
        };
        back.* = file.*;
        back.facts = facts.json_read(arena, &.{text.items}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FactsDamaged => unreachable, // `json_write` wrote it.
        };
        assert(back.hash() == file.hash());
    }
    const project: facts.Project = .{
        .files = files,
        .registry = made.registry,
        .options = made.options,
    };
    const paths = try arena.alloc([]const u8, scan.sources.len);
    for (scan.sources, paths) |source, *path| path.* = source.path;
    const returned = try scan_of_project(arena, &project, paths);
    // Nothing is lost on the way, and nothing is there that was not.
    assert(returned.annotations.len == scan.annotations.len);
    assert(returned.targets.len == scan.targets.len);
    assert(returned.statuses.len == scan.statuses.len);

    // What came back says what was given, of every file: a build writes
    // files only from facts that it reads as it wrote them.
    const again = try project_of_scan(arena, &returned);
    assert(again.files.len == files.len);
    for (again.files, files) |*file, *first| assert(file.hash() == first.hash());
    return returned;
}

// =====================================================================
// To facts
// =====================================================================

pub fn project_of_scan(
    arena: std.mem.Allocator,
    scan: *const Scan,
) error{OutOfMemory}!facts.Project {
    assert(scan.annotations.len == scan.reads.len);
    // The annotations come file by file, in the order of the files.
    for (scan.annotations, 0..) |*ann, index| {
        assert(ann.file_index < scan.sources.len);
        if (index > 0) assert(scan.annotations[index - 1].file_index <= ann.file_index);
    }
    const files = try arena.alloc(facts.File, scan.sources.len);
    var annotations_made: usize = 0;
    for (scan.sources, files, 0..) |*source, *file, index| {
        var maker: Maker = .{
            .scan = scan,
            .source = source,
            .made = std.ArrayList(Fact).init(arena),
            .of_project = std.ArrayList(Fact).init(arena),
        };
        for (scan.annotations, scan.reads) |*ann, *read| {
            if (ann.file_index != index) continue;
            try maker.annotation_make(ann, read);
            annotations_made += 1;
        }
        const own: u32 = @intCast(maker.made.items.len);
        for (maker.of_project.items) |fact| {
            var placed = fact;
            // A plan is under its function, and the others under one of these.
            if (fact.kind != .plan) placed.under += own;
            try maker.made.append(placed);
        }
        assert(facts.facts_own(maker.made.items).len == own);
        file.* = .{
            .path = source.path,
            .language = switch (diagnostic.Language.of_path(source.path)) {
                .typescript => .typescript,
                .zig => .zig,
                .rust => .rust,
            },
            .bytes = source.bytes,
            .text_hash = source.text_hash,
            .made_by = facts.made_by(),
            .facts = maker.made.items,
        };
    }
    // Every annotation is of one file of the scan: none is left out.
    assert(annotations_made == scan.annotations.len);
    std.mem.sort(facts.File, files, {}, struct {
        fn less(_: void, a: facts.File, b: facts.File) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.less);
    facts.files_check(files);
    return .{ .files = files, .registry = scan.registry, .options = scan.options };
}

/// The facts of one file, in the order its annotations are written.
const Maker = struct {
    scan: *const Scan,
    source: *const Source,
    made: std.ArrayList(Fact),
    /// The plans, each with what the server runs for it: they follow the
    /// action's route, which may be in another file, and are put last
    /// (`facts.facts_own`). Under what one is, unless it is a plan, is its
    /// place in this list until then.
    of_project: std.ArrayList(Fact),

    /// The annotation whose facts are being made.
    ann: *const Annotation = undefined,

    /// The fact's place in the list, for the facts under it.
    fn add(maker: *Maker, fact: Fact) error{OutOfMemory}!u32 {
        const seq: u32 = @intCast(maker.made.items.len);
        try maker.made.append(fact);
        return seq;
    }

    /// The same, in the list of what is the project's.
    fn of_project_add(maker: *Maker, fact: Fact) error{OutOfMemory}!u32 {
        const seq: u32 = @intCast(maker.of_project.items.len);
        try maker.of_project.append(fact);
        return seq;
    }

    fn place(maker: *const Maker, span: Span, under: u32) facts.Place {
        return .{
            .lifecycle = lifecycle_of(maker.ann.phase),
            .under = under,
            .start = span.start,
            .end = span.end,
            .line = maker.source.line_of(span.start),
            .action = maker.ann.operation,
        };
    }

    fn annotation_make(maker: *Maker, ann: *const Annotation, read: *const Read) !void {
        maker.ann = ann;
        const at = maker.place(ann.span, facts.none);
        assert(at.line == ann.line);
        const under = try maker.add(facts.annotation_fact(at, .{
            .binds = switch (ann.binding) {
                .function => .function,
                .none => .none,
                .skipped => .skipped,
                .refused => unreachable, // The build stopped.
            },
            .comment_refused = ann.directive_refused,
            .function = if (ann.binding == .function) ann.binding.function.name else "",
        }));
        try maker.directives_make(under);
        if (ann.phase == .execute) {
            const mutation: facts.Mutation = if (read.may_write) .yes else .no;
            _ = try maker.add(facts.mutation_fact(maker.place(ann.span, under), mutation));
        }
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => return maker.statuses_make(under),
        };
        const span: Span = .{ .start = function.declaration.start, .end = function.body.end };
        const function_at = maker.place(span, under);
        assert(function_at.line == function.line);
        const function_seq = try maker.add(facts.function_fact(function_at, .{
            .name = function.name,
            .body_start = function.body.start,
            // The build binds no other (`declaration_parse`).
            .exported = true,
            .asynchronous = read.asynchronous,
            .expression = function.body_kind == .expression,
        }));
        if (read.context_type) |name| {
            _ = try maker.add(facts.declared_fact(maker.place(span, function_seq), .{
                .what = .context_type,
                .name = name,
            }));
        }
        try maker.statuses_make(function_seq);
        if (ann.phase == .prefetch) try maker.prefetch_make(span, function_seq);
        if (ann.route_gives) |*gives| try maker.route_make(gives, span, function_seq);
        if (ann.phase != .worker) return;
        for (maker.scan.targets) |target| {
            if (!std.mem.eql(u8, target.worker, ann.operation)) continue;
            // A directive's (`directives_make`).
            if (target.failure) continue;
            _ = try maker.add(facts.call_fact(maker.place(target.site, function_seq), .{
                .what = .action,
                .name = target.operation,
            }));
        }
    }

    fn directives_make(maker: *Maker, under: u32) !void {
        const ann = maker.ann;
        const at = maker.place(ann.span, under);
        if (ann.route_match) |match| {
            _ = try maker.add(facts.directive_fact(maker.place(match.span, under), .{
                .what = .match,
                .name = @tagName(match.method),
                .text = match.pattern,
            }));
            for (match.query_params) |name| {
                _ = try maker.add(facts.directive_fact(at, .{ .what = .query, .name = name }));
            }
        }
        for (ann.param_hints[0..ann.param_hint_count]) |hint| {
            assert(hint.?.source == .json_array);
            _ = try maker.add(facts.directive_fact(at, .{
                .what = .parameter_hint,
                .name = hint.?.field,
                .text = hint.?.subfield,
            }));
        }
        if (ann.timeout_ms) |duration_ms| {
            _ = try maker.add(facts.directive_fact(at, .{
                .what = .timeout,
                .duration_ms = duration_ms,
            }));
        }
        if (ann.failed) |name| {
            const named = maker.place(ann.failed_span.?, under);
            _ = try maker.add(facts.directive_fact(named, .{ .what = .failed, .name = name }));
        }
        if (ann.every_ms) |duration_ms| {
            _ = try maker.add(facts.directive_fact(at, .{
                .what = .every,
                .duration_ms = duration_ms,
            }));
        }
        if (ann.live) _ = try maker.add(facts.directive_fact(at, .{ .what = .live }));
    }

    fn statuses_make(maker: *Maker, under: u32) !void {
        if (maker.ann.phase != .execute) return;
        for (maker.scan.statuses) |operation| {
            if (!std.mem.eql(u8, operation.operation, maker.ann.operation)) continue;
            for (operation.statuses, operation.places) |name, span| {
                _ = try maker.add(facts.status_fact(maker.place(span, under), .{
                    .name = name,
                }));
            }
            return;
        } else unreachable; // Every [handle] has its statuses, or was refused.
    }

    /// A prefetch beside the server: what the server runs ahead of it, or
    /// why it runs nothing, and the names of its rows.
    fn prefetch_make(maker: *Maker, span: Span, function: u32) !void {
        const ann = maker.ann;
        if (!runs_beside(ann)) {
            assert(ann.two_trips == null);
            assert(ann.prefetch_queries.len == 0);
            assert(ann.prefetch_keys.len == 0);
            return;
        }
        const under = maker.place(span, function);
        for (ann.prefetch_keys, 0..) |key, order| {
            _ = try maker.add(key_make(under, key, order));
        }
        if (ann.asked) |asked| try maker.asked_make(under, asked);
        const plan: facts.Plan = if (ann.two_trips) |why| switch (why) {
            inline else => |tag| @field(facts.Plan, @tagName(tag)),
        } else .one_trip;
        const plan_seq = try maker.of_project_add(facts.plan_fact(under, plan));
        if (plan != .one_trip) assert(ann.prefetch_queries.len == 0);
        if (ann.prefetch_queries.len > 0) {
            assert(ann.prefetch_queries.len == ann.prefetch_keys.len);
        }
        assert(ann.prefetch_queries.len == ann.prefetch_server_queries.len);
        for (ann.prefetch_queries, ann.prefetch_server_queries) |query, server_params| {
            const query_at = maker.place(span, plan_seq);
            try maker.query_make(.project, query_at, &query, server_params);
        }
    }

    /// What the prefetch asks, which its own file says, whatever the plan.
    fn asked_make(maker: *Maker, under: facts.Place, asked: scanner.PrefetchPlan) !void {
        const ann = maker.ann;
        const why: facts.Asked = switch (asked) {
            .one_trip => .queries,
            .two_trips => |why| switch (why) {
                // These two are the project's to say.
                .route, .keys => unreachable,
                inline else => |tag| @field(facts.Asked, @tagName(tag)),
            },
        };
        // The plan follows from it: where that is two trips by itself, for
        // the same reason, and else for the route alone.
        if (why == .queries) {
            assert(ann.two_trips == null or ann.two_trips.? == .route);
        } else {
            assert(ann.two_trips.? == asked.two_trips);
        }
        const asked_seq = try maker.add(facts.asked_fact(under, why));
        if (why != .queries) return;
        assert(asked.one_trip.len == ann.prefetch_keys.len);
        var at = under;
        at.under = asked_seq;
        for (asked.one_trip) |*query| try maker.query_make(.file, at, query, &.{});
    }

    /// Where a route takes the id and each field of its data from.
    fn route_make(maker: *Maker, gives: *const RouteTrace, span: Span, function: u32) !void {
        assert(maker.ann.phase == .translate);
        const at = maker.place(span, function);
        _ = try maker.add(facts.route_value_fact(at, route_value_to(gives.id)));
        // One that is not followed has no field (`annotation_zig_plan.files_read`).
        for (gives.body.fields) |field| {
            const field_seq = try maker.add(facts.declared_fact(at, .{
                .what = .data_field,
                .name = field.name,
            }));
            const value_at = maker.place(span, field_seq);
            _ = try maker.add(facts.route_value_fact(value_at, route_value_to(field.value)));
        }
    }

    fn key_make(at: facts.Place, key: PrefetchKey, order: usize) Fact {
        return facts.key_fact(at, .{
            .name = key.key,
            .order = @intCast(order),
            .gives = switch (key.mode) {
                .query => .row,
                .query_all => .list,
            },
        });
    }

    /// A query with its parameters and its key: as the file asks it, which
    /// is the file's own, or as the server runs it, with where it takes each
    /// parameter from, which is the project's.
    fn query_make(
        maker: *Maker,
        comptime of: enum { file, project },
        at: facts.Place,
        query: *const PrefetchQuery,
        server_params: []const ServerParam,
    ) !void {
        const fact_add = switch (of) {
            .file => add,
            .project => of_project_add,
        };
        assert(server_params.len == if (of == .file) 0 else query.params.len);
        const query_seq = try fact_add(maker, facts.query_fact(at, .{
            .gives = switch (query.mode) {
                .query => .row,
                .query_all => .list,
            },
            .sql = query.sql,
            // The server runs no other ahead (`prefetch_plan`).
            .word = "select",
            .plain = true,
            .values = @intCast(query.params.len),
        }));
        var under = at;
        under.under = query_seq;
        for (query.params) |param| {
            _ = try fact_add(maker, facts.parameter_fact(under, parameter_of_spec(param)));
        }
        for (server_params) |param| {
            const parameter = parameter_of_server(param);
            _ = try fact_add(maker, facts.server_parameter_fact(under, parameter));
        }
        for (maker.ann.prefetch_keys, 0..) |key, order| {
            if (!std.mem.eql(u8, key.key, query.key)) continue;
            _ = try fact_add(maker, key_make(under, key, order));
            break;
        } else unreachable; // `prefetch_queries_named`, or the struct's own field.
    }
};

fn lifecycle_of(phase: Phase) facts.Lifecycle {
    return switch (phase) {
        .translate => .route,
        .prefetch => .prefetch,
        .execute => .handle,
        .render => .render,
        .worker => .worker,
        .cron => .cron,
    };
}

/// Whether the annotation's function runs in a program beside the server.
fn runs_beside(ann: *const Annotation) bool {
    return ann.zig_in_process or diagnostic.Language.of_path(ann.file) == .typescript;
}

fn parameter_of_spec(param: ParamSpec) facts.Parameter {
    return switch (param.source) {
        .id => .{ .source = .id },
        .body_field => .{ .source = .body_field, .field = param.field },
        .literal_int => .{ .source = .literal, .literal = param.int_val },
        .body_json_array => .{
            .source = .body_list,
            .field = param.field,
            .subfield = param.subfield,
        },
        .now => .{ .source = .now },
        .visitor => .{ .source = .visitor },
        .user => .{ .source = .user },
    };
}

fn parameter_of_server(param: ServerParam) facts.ServerParameter {
    return switch (param) {
        .path_id => .{ .source = .path_id },
        .path_param => |name| .{ .source = .path_parameter, .name = name },
        .body_field => |field| .{
            .source = .body_field,
            .name = field.field,
            .absent = absent_to(field.absent),
        },
        .query_param => |query| .{
            .source = .query_parameter,
            .name = query.name,
            .text = query.fallback,
            .absent = absent_to(query.absent),
        },
        .no_id => .{ .source = .no_id },
        .literal_int => |literal| .{ .source = .literal, .literal = literal },
        .body_json_array => |list| .{
            .source = .body_list,
            .name = list.field,
            .text = list.subfield,
        },
        .now => .{ .source = .now },
        .visitor => .{ .source = .visitor },
        .user => .{ .source = .user },
    };
}

fn route_value_to(value: RouteValue) facts.RouteValue {
    return switch (value) {
        .unknown => .{ .source = .not_followed },
        .path_param => |name| .{ .source = .path_parameter, .name = name },
        .body_field => |field| .{
            .source = .body_field,
            .name = field.field,
            .absent = absent_to(field.absent),
        },
        .query_param => |query| .{
            .source = .query_parameter,
            .name = query.name,
            .text = query.fallback,
            .absent = absent_to(query.absent),
        },
        .no_id => .{ .source = .no_id },
    };
}

const Absent = @FieldType(scanner.QueryValue, "absent");

fn absent_to(absent: Absent) facts.ServerParameter.Absent {
    return switch (absent) {
        inline else => |tag| @field(facts.ServerParameter.Absent, @tagName(tag)),
    };
}
