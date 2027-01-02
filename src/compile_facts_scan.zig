//! Between the scan's lists and the facts of a compile
//! (`packages/compiler/src/compile_facts.zig`): what the scan knows of a
//! project once every check passed is made into facts (`project_of_scan`),
//! and the lists its emitters take are made of facts again
//! (`scan_of_project`). `round` takes a project through both and through
//! the facts' stored form, so a generated file holds nothing that the facts
//! do not say: what they lack is missing from it, and `ci -- scan` sees it.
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
const facts = @import("compile_facts");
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
const TwoTrips = scanner.TwoTrips;
const RouteTrace = scanner.RouteTrace;
const RouteValue = scanner.RouteValue;
const WorkerTarget = scanner.WorkerTarget;

/// A whole project, as the emitters are given it.
pub const Scan = struct {
    /// In the order the scan read them: `Annotation.file_index` is of it.
    sources: []const Source,
    annotations: []const Annotation,
    /// What was read of each annotation's function, at its index.
    reads: []const Read,
    targets: []const WorkerTarget,
    /// Each with its places (`statuses_place`), in the annotations' order.
    statuses: []const OperationStatuses,
    registry: []const facts.Numbered,
    options: facts.Options,
};

pub const Source = struct {
    path: []const u8,
    bytes: u32,
    text_hash: u128,
    /// Bytes of the file whose lines are known, in order. Of a file that
    /// was read they are the first byte of every line; of one made of
    /// facts, where each fact is.
    lines: []const LineAt,

    const LineAt = struct { at: u32, line: u32 };

    /// The line of the byte `at`, which is one the lines are known for.
    fn line_of(source: *const Source, at: u32) u32 {
        const after = std.sort.upperBound(LineAt, source.lines, at, struct {
            fn order(wanted: u32, known: LineAt) std.math.Order {
                return std.math.order(wanted, known.at);
            }
        }.order);
        assert(after > 0);
        return source.lines[after - 1].line;
    }
};

/// What an emitter asks of a function's code, read of it once.
pub const Read = struct {
    /// Of a `[handle]`: `scanner.operation_may_write`. Else false.
    may_write: bool,
    /// Of a function in TypeScript. Else false.
    asynchronous: bool,
    /// Of a Zig action beside the server: `zig_phases.context_type`.
    context_type: ?[]const u8,
};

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

fn route_value_from(value: facts.RouteValue) RouteValue {
    return switch (value.source) {
        .not_followed => .unknown,
        .path_parameter => .{ .path_param = value.name },
        .body_field => .{ .body_field = .{
            .field = value.name,
            .absent = absent_from(value.absent),
        } },
        .query_parameter => .{ .query_param = .{
            .name = value.name,
            .absent = absent_from(value.absent),
            .fallback = value.text,
        } },
        .no_id => .no_id,
    };
}

const Absent = @FieldType(scanner.QueryValue, "absent");

fn absent_to(absent: Absent) facts.ServerParameter.Absent {
    return switch (absent) {
        inline else => |tag| @field(facts.ServerParameter.Absent, @tagName(tag)),
    };
}

fn absent_from(absent: facts.ServerParameter.Absent) Absent {
    return switch (absent) {
        inline else => |tag| @field(Absent, @tagName(tag)),
    };
}

// =====================================================================
// From facts
// =====================================================================

/// The lists of `project`, whose files are `paths` in the order the lists
/// are to have: the scan's, in which an output that is not sorted is
/// written. Of files' own facts alone (`facts.facts_own`) no prefetch has a
/// plan yet: `annotation_zig_plan.plans_join` makes it of these lists.
pub fn scan_of_project(
    arena: std.mem.Allocator,
    project: *const facts.Project,
    paths: []const []const u8,
) error{OutOfMemory}!Scan {
    assert(paths.len == project.files.len);
    facts.files_check(project.files);
    var lists: Lists = .{
        .arena = arena,
        .zig = project.options.zig,
        .annotations = std.ArrayList(Annotation).init(arena),
        .reads = std.ArrayList(Read).init(arena),
        .targets = std.ArrayList(WorkerTarget).init(arena),
        .statuses = std.ArrayList(OperationStatuses).init(arena),
    };
    const sources = try arena.alloc(Source, paths.len);
    for (paths, sources, 0..) |path, *source, index| {
        const file = for (project.files) |*file| {
            if (std.mem.eql(u8, file.path, path)) break file;
        } else unreachable; // They are as many, and no path is there twice.
        source.* = .{
            .path = file.path,
            .bytes = file.bytes,
            .text_hash = file.text_hash,
            .lines = try lines_of(arena, file.facts),
        };
        try lists.file_take(file, @intCast(index));
    }
    return .{
        .sources = sources,
        .annotations = lists.annotations.items,
        .reads = lists.reads.items,
        .targets = lists.targets.items,
        .statuses = lists.statuses.items,
        .registry = project.registry,
        .options = project.options,
    };
}

/// Where each fact is, in order.
fn lines_of(arena: std.mem.Allocator, list: []const Fact) ![]const Source.LineAt {
    const lines = try arena.alloc(Source.LineAt, list.len);
    for (list, lines) |fact, *line| line.* = .{ .at = fact.start, .line = fact.line };
    std.mem.sort(Source.LineAt, lines, {}, struct {
        fn less(_: void, a: Source.LineAt, b: Source.LineAt) bool {
            return a.at < b.at;
        }
    }.less);
    return lines;
}

const Lists = struct {
    arena: std.mem.Allocator,
    zig: @FieldType(facts.Options, "zig"),
    annotations: std.ArrayList(Annotation),
    reads: std.ArrayList(Read),
    targets: std.ArrayList(WorkerTarget),
    statuses: std.ArrayList(OperationStatuses),

    /// The annotations of one file, each with the facts that follow it up
    /// to the next one.
    fn file_take(lists: *Lists, file: *const facts.File, file_index: u16) !void {
        const own = facts.facts_own(file.facts);
        var start: usize = 0;
        while (start < own.len) {
            assert(own[start].kind == .annotation);
            var end = start + 1;
            while (end < own.len) : (end += 1) {
                if (own[end].kind == .annotation) break;
            }
            var taker: Taker = .{
                .lists = lists,
                .first = @intCast(start),
                .ann = lists.annotation_take(file, &own[start], file_index),
                .queries = std.ArrayList(Taker.Query).init(lists.arena),
                .keys = std.ArrayList(facts.Key).init(lists.arena),
                .statuses = std.ArrayList([]const u8).init(lists.arena),
                .places = std.ArrayList(Span).init(lists.arena),
                .fields = std.ArrayList(RouteTrace.Field).init(lists.arena),
            };
            for (own[start + 1 .. end], start + 1..) |*fact, seq| {
                try taker.take(file.facts, fact, @intCast(seq));
            }
            try taker.finish();
            start = end;
        }
    }

    fn annotation_take(
        lists: *const Lists,
        file: *const facts.File,
        fact: *const Fact,
        file_index: u16,
    ) Annotation {
        const annotation = facts.annotation_of(fact);
        return .{
            .phase = switch (fact.lifecycle) {
                .route => .translate,
                .prefetch => .prefetch,
                .handle => .execute,
                .render => .render,
                .worker => .worker,
                .cron => .cron,
                .none => unreachable,
            },
            .operation = fact.action,
            .file = file.path,
            .line = fact.line,
            .file_index = file_index,
            .span = span_of(fact),
            .binding = switch (annotation.binds) {
                // Its function's fact is next (`Taker.take`).
                .function, .none => .none,
                .skipped => .skipped,
                .refused => .refused,
            },
            .zig_in_process = switch (file.language) {
                .typescript, .sql => false,
                .zig => lists.zig == .process,
                .rust => true,
            },
            .directive_refused = annotation.comment_refused,
        };
    }
};

fn span_of(fact: *const Fact) Span {
    return .{ .start = fact.start, .end = fact.end };
}

/// One annotation, while its facts are read.
const Taker = struct {
    lists: *Lists,
    /// The place of its own fact in the file's list.
    first: u32,
    ann: Annotation,
    read: Read = .{ .may_write = false, .asynchronous = false, .context_type = null },
    targets_made: u32 = 0,
    queries: std.ArrayList(Query),
    keys: std.ArrayList(facts.Key),
    statuses: std.ArrayList([]const u8),
    places: std.ArrayList(Span),
    /// The fields of the data a route gives.
    fields: std.ArrayList(RouteTrace.Field),

    const Query = struct {
        query: PrefetchQuery,
        server_params: []const ServerParam,
    };

    fn take(taker: *Taker, list: []const Fact, fact: *const Fact, seq: u32) !void {
        const ann = &taker.ann;
        assert(std.mem.eql(u8, fact.action, ann.operation));
        assert(fact.under >= taker.first);
        assert(fact.under < seq);
        assert(facts.under_allows(fact.kind, list[fact.under].kind));
        switch (fact.kind) {
            .directive => try taker.directive_take(fact),
            .mutation => taker.read.may_write = switch (facts.mutation_of(fact)) {
                .yes, .unknown => true,
                .no => false,
            },
            .function => {
                const function = facts.function_of(fact);
                const header_end = function.body_start - @intFromBool(!function.expression);
                taker.read.asynchronous = function.asynchronous;
                ann.binding = .{
                    .function = .{
                        .name = function.name,
                        .line = fact.line,
                        // The `;` after a body is not kept: nothing asks for it.
                        .declaration = span_of(fact),
                        .header = .{ .start = fact.start, .end = header_end },
                        .body = .{ .start = function.body_start, .end = fact.end },
                        .body_kind = if (function.expression) .expression else .block,
                    },
                };
                var plans = facts.facts_under(list, .plan, seq);
                if (plans.next()) |plan| {
                    ann.two_trips = switch (facts.plan_of(plan)) {
                        .one_trip => null,
                        inline else => |tag| @field(TwoTrips, @tagName(tag)),
                    };
                    var queries = facts.facts_under(list, .query, plans.seq());
                    while (queries.next()) |query| {
                        const taken = try taker.query_take(list, query, queries.seq());
                        try taker.queries.append(taken);
                    }
                }
            },
            .asked => try taker.asked_take(list, fact, seq),
            .route_value => try taker.route_value_take(list, fact),
            .declared => {
                const declared = facts.declared_of(fact);
                if (declared.what == .context_type) taker.read.context_type = declared.name;
            },
            .status => {
                try taker.statuses.append(facts.status_of(fact).name);
                try taker.places.append(span_of(fact));
            },
            .call => {
                const call = facts.call_of(fact);
                if (call.what != .action) return;
                try taker.target_add(call.name, false, span_of(fact));
            },
            .plan, .server_parameter => unreachable, // `facts_own`.
            .query, .parameter => {}, // Taken with what the prefetch asks.
            .key => switch (list[fact.under].kind) {
                .function => try taker.keys.append(facts.key_of(fact)),
                .query => {}, // Taken with its query.
                else => unreachable,
            },
            .annotation => unreachable, // `file_take` cut before it.
            // No emitter asks for these yet.
            .import, .use => {},
            .table, .column, .constraint, .index, .migration => unreachable,
        }
    }

    fn asked_take(taker: *Taker, list: []const Fact, fact: *const Fact, seq: u32) !void {
        const ann = &taker.ann;
        assert(ann.phase == .prefetch);
        assert(ann.asked == null);
        ann.asked = switch (facts.asked_of(fact)) {
            .queries => queries: {
                var queries = std.ArrayList(PrefetchQuery).init(taker.lists.arena);
                var given = facts.facts_under(list, .query, seq);
                while (given.next()) |query| {
                    const taken = try taker.query_take(list, query, given.seq());
                    // Where the server takes them from is the plan's.
                    assert(taken.server_params.len == 0);
                    try queries.append(taken.query);
                }
                break :queries .{ .one_trip = queries.items };
            },
            inline else => |why| .{ .two_trips = @field(TwoTrips, @tagName(why)) },
        };
    }

    /// The id, or the value of the field it is under.
    fn route_value_take(taker: *Taker, list: []const Fact, fact: *const Fact) !void {
        const ann = &taker.ann;
        assert(ann.phase == .translate);
        const value = route_value_from(facts.route_value_of(fact));
        const over = &list[fact.under];
        if (over.kind == .function) {
            assert(ann.route_gives == null);
            ann.route_gives = .{ .id = value, .body = .{ .fields = &.{} } };
            return;
        }
        assert(ann.route_gives != null);
        const field = facts.declared_of(over);
        assert(field.what == .data_field);
        try taker.fields.append(.{ .name = field.name, .value = value });
    }

    fn directive_take(taker: *Taker, fact: *const Fact) !void {
        const ann = &taker.ann;
        const directive = facts.directive_of(fact);
        switch (directive.what) {
            .match => ann.route_match = .{
                .method = std.meta.stringToEnum(
                    @FieldType(scanner.RouteMatch, "method"),
                    directive.name,
                ).?,
                .pattern = directive.text,
                .span = span_of(fact),
            },
            .query => {
                const match = &ann.route_match.?;
                match.query_params = try std.mem.concat(taker.lists.arena, []const u8, &.{
                    match.query_params, &.{directive.name},
                });
            },
            .parameter_hint => {
                ann.param_hints[ann.param_hint_count] = .{
                    .source = .json_array,
                    .field = directive.name,
                    .subfield = directive.text,
                };
                ann.param_hint_count += 1;
            },
            .timeout => ann.timeout_ms = directive.duration_ms,
            .failed => {
                ann.failed = directive.name;
                ann.failed_span = span_of(fact);
                try taker.target_add(directive.name, true, span_of(fact));
            },
            .every => ann.every_ms = directive.duration_ms,
            .live => ann.live = true,
        }
    }

    fn target_add(taker: *Taker, operation: []const u8, failure: bool, site: Span) !void {
        assert(taker.ann.phase == .worker);
        // First what it names for its failure, as `worker_targets`.
        if (failure) assert(taker.targets_made == 0);
        taker.targets_made += 1;
        try taker.lists.targets.append(.{
            .worker = taker.ann.operation,
            .operation = operation,
            .failure = failure,
            .site = site,
        });
    }

    fn query_take(taker: *Taker, list: []const Fact, fact: *const Fact, seq: u32) !Query {
        const arena = taker.lists.arena;
        const query = facts.query_of(fact);
        var params = std.ArrayList(ParamSpec).init(arena);
        var given = facts.facts_under(list, .parameter, seq);
        while (given.next()) |parameter| {
            try params.append(spec_of_parameter(facts.parameter_of(parameter)));
        }
        var server_params = std.ArrayList(ServerParam).init(arena);
        var taken = facts.facts_under(list, .server_parameter, seq);
        while (taken.next()) |parameter| {
            try server_params.append(server_of_parameter(facts.server_parameter_of(parameter)));
        }
        assert(params.items.len == query.values.?);
        // Of one the server runs, and not of what the file asks.
        const planned = list[fact.under].kind == .plan;
        assert(server_params.items.len == if (planned) query.values.? else 0);
        var keys = facts.facts_under(list, .key, seq);
        const key = facts.key_of(keys.next().?);
        assert(keys.next() == null);
        return .{
            .query = .{
                .sql = query.sql,
                .mode = switch (query.gives) {
                    .row => .query,
                    .list => .query_all,
                    .write => unreachable, // A prefetch writes nothing.
                },
                .params = params.items,
                .key = key.name,
            },
            .server_params = server_params.items,
        };
    }

    fn finish(taker: *Taker) !void {
        const arena = taker.lists.arena;
        const ann = &taker.ann;
        const queries = try arena.alloc(PrefetchQuery, taker.queries.items.len);
        const server_queries = try arena.alloc([]const ServerParam, queries.len);
        for (taker.queries.items, queries, server_queries) |*from, *query, *server_query| {
            query.* = from.query;
            server_query.* = from.server_params;
        }
        ann.prefetch_queries = queries;
        ann.prefetch_server_queries = server_queries;
        const keys = try arena.alloc(PrefetchKey, taker.keys.items.len);
        for (taker.keys.items, keys, 0..) |from, *key, order| {
            assert(from.order == order);
            key.* = .{ .key = from.name, .mode = switch (from.gives) {
                .row => .query,
                .list => .query_all,
            } };
        }
        ann.prefetch_keys = keys;
        if (ann.route_gives) |*gives| gives.body = .{ .fields = taker.fields.items };
        if (ann.phase == .execute) try taker.lists.statuses.append(.{
            .operation = ann.operation,
            .statuses = taker.statuses.items,
            .places = taker.places.items,
        });
        try taker.lists.annotations.append(ann.*);
        try taker.lists.reads.append(taker.read);
    }
};

fn spec_of_parameter(parameter: facts.Parameter) ParamSpec {
    return .{
        .source = switch (parameter.source) {
            .id => .id,
            .body_field => .body_field,
            .literal => .literal_int,
            .body_list => .body_json_array,
            .now => .now,
            .visitor => .visitor,
            .user => .user,
            .not_followed => unreachable, // Then it takes two trips.
        },
        .field = parameter.field,
        .subfield = parameter.subfield,
        .int_val = parameter.literal,
    };
}

fn server_of_parameter(parameter: facts.ServerParameter) ServerParam {
    return switch (parameter.source) {
        .path_id => .path_id,
        .path_parameter => .{ .path_param = parameter.name },
        .body_field => .{ .body_field = .{
            .field = parameter.name,
            .absent = absent_from(parameter.absent),
        } },
        .query_parameter => .{ .query_param = .{
            .name = parameter.name,
            .absent = absent_from(parameter.absent),
            .fallback = parameter.text,
        } },
        .no_id => .no_id,
        .literal => .{ .literal_int = parameter.literal },
        .body_list => .{ .body_json_array = .{
            .field = parameter.name,
            .subfield = parameter.text,
        } },
        .now => .now,
        .visitor => .visitor,
        .user => .user,
    };
}
