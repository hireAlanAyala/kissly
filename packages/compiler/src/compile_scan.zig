//! The lists of a scan: what the generated files are written from. The
//! scanner makes them of a project's source, and they are made again of
//! its facts. Types and a few small functions of them; what reads source
//! or refuses a project is the scanner's (`src/annotation_scanner.zig`),
//! which names these as its own.
//!
//! Only `std` is imported: the application's actions take this file too.

const std = @import("std");
const assert = std.debug.assert;

/// The longest name of an action or a status: the build's
/// (`operation_name_size_max` in `src/build_diagnostic.zig`). The scanner
/// holds the two equal.
pub const name_bytes_max = 255;

/// A part of a file's content, by byte offsets: `start <= end <=
/// content.len`.
pub const Span = struct {
    start: u32,
    end: u32,

    pub fn text(span: Span, content: []const u8) []const u8 {
        assert(span.start <= span.end);
        assert(span.end <= content.len);
        return content[span.start..span.end];
    }

    /// The span of `slice`, which is a part of `content`.
    pub fn of(content: []const u8, slice: []const u8) Span {
        const content_start = @intFromPtr(content.ptr);
        const slice_start = @intFromPtr(slice.ptr);
        assert(slice_start >= content_start);
        assert(slice_start + slice.len <= content_start + content.len);
        const start: u32 = @intCast(slice_start - content_start);
        return .{ .start = start, .end = start + @as(u32, @intCast(slice.len)) };
    }
};

/// Phases the scanner recognizes.
pub const Phase = enum {
    translate,
    prefetch,
    execute,
    render,
    worker,
    /// `// [cron] .name`: the operation runs on a schedule, its
    /// `// every` directive's, instead of for a request. It annotates
    /// no function of its own: the operation's `[prefetch]` and
    /// `[handle]` follow it in the file.
    cron,
};

/// Runtime where handlers in a given language execute. Closed enum —
/// matches TB's `Language` enum at `tigerbeetle/src/scripts/release.zig:32`
/// and `ci.zig:16`. New adapters add a tag here; Phase 2's dispatcher
/// switches on this enum exhaustively, catching mis-routed handlers at
/// compile time. Manifest emission stringifies via `@tagName`.
pub const Runtime = enum {
    native,
    sidecar,
    // Polyglot future: `python`, `ruby`, `go`, etc. — added when adapters land.
};

pub const BodyKind = enum { block, expression };

/// The function an annotation binds, as its declaration writes it.
pub const Function = struct {
    /// What the adapter imports it by: a slice of the content.
    name: []const u8,
    /// The line of the declaration's first byte, counted from 1.
    line: u32,
    /// From the declaration's first byte to the end of its body, and the
    /// `;` that follows it, when one does.
    declaration: Span,
    /// From the declaration's first byte to where its body begins: its
    /// name, parameters and return type (an arrow's `=>` too).
    header: Span,
    /// A block: past its `{`, through the `}` that closes it. An
    /// expression: from its first byte after the `=>` to the `;` that
    /// ends it.
    body: Span,
    body_kind: BodyKind,
};

/// What an annotation binds.
pub const Binding = union(enum) {
    /// A `[cron]`: it annotates no function of its own.
    none,
    /// A request's `[handle]` with no function: nothing to write.
    skipped,
    function: Function,
    /// What is under the annotation was refused: a declaration the build
    /// cannot bind, or nothing under a phase that needs a function
    /// (`file_scan`). The annotation is registered all the same, so that
    /// its operation is not also said to lack the phase, or to be of
    /// another kind; nothing reads a body it does not have. The build
    /// stops on the refusal before it writes anything.
    refused,
};

/// Parsed route match directive — `// match GET /products/:id`.
/// Optional query param names — `// query q` extracts ?q= into params.
pub const RouteMatch = struct {
    method: Method,
    pattern: []const u8,
    /// The `// match` comment, in its annotation's file.
    span: Span,
    /// The `// query` names: with the path's parameters, at most
    /// `parse.max_route_params` (`Walk.query_take`). The list and
    /// each name are the scan's allocator's (an arena, in the build),
    /// as `pattern` is: a copy of this struct, or of the annotation it
    /// is in, holds the same list, and nothing here points into the
    /// struct itself.
    query_params: []const []const u8 = &.{},

    /// HTTP methods recognized in match directives: the framework's
    /// http.Method, which the scanner holds them to.
    pub const Method = enum { get, post, put, delete };

    /// Free the duped pattern. Single free site for the single dupe site.
    pub fn deinit(self: RouteMatch, allocator: std.mem.Allocator) void {
        allocator.free(self.pattern);
        // query param names are duped too, and their list
        for (self.query_params) |name| allocator.free(name);
        allocator.free(self.query_params);
    }
};

/// Extracted prefetch query specification — used to generate
/// project.generated.zig for 1-RT dispatch. The framework
/// executes these SQL queries natively instead of calling
/// the sidecar for the prefetch phase.
pub const PrefetchQuery = struct {
    sql: []const u8,
    mode: enum { query, query_all },
    params: []const ParamSpec,
    key: []const u8, // return key name e.g. "product", "products"
};

pub const ParamSpec = struct {
    /// `now` is `ctx.now`, the operation's time, used as it is: no
    /// arithmetic on it (`ctx.now - 1000` is not read, and the
    /// operation takes two round trips, where the sidecar runs the
    /// prefetch and the arithmetic is the handler's own). `visitor`
    /// and `user` are `ctx.visitor` and `ctx.user`, who is asking, used
    /// as they are, in the same way.
    source: enum { id, body_field, literal_int, body_json_array, now, visitor, user },
    field: []const u8, // body field name when source = .body_field or .body_json_array
    /// Nested field for body_json_array (e.g. "product_id" from items[].product_id).
    subfield: []const u8 = "",
    int_val: i64, // value when source = .literal_int
};

pub const PrefetchMode = @TypeOf(@as(PrefetchQuery, undefined).mode);

/// The name a prefetch returns a query under, and how the query reads.
pub const PrefetchKey = struct { key: []const u8, mode: PrefetchMode };

/// What the server does when a body field is not in the request (or is
/// not a JSON string), or a query parameter is not in the request's
/// query, mirroring what `route` does with it.
pub const Absent = enum {
    /// `parsed.field ?? null`, `req.params.name ?? null`: the query
    /// gets NULL. `parsed.field`, `req.params.name`: the handler sees
    /// undefined, which the SDK gives no query: it refuses the server's
    /// NULL, and the action fails where its prefetch gives the value.
    null_value,
    /// `String(parsed.field || "")`.
    empty,
    /// `req.params.name ?? "text"`: the text when it is absent.
    fallback,
    /// `req.params.name || "text"`: the text when it is absent or
    /// empty.
    fallback_or_empty,
};

/// A `// query` parameter of the route as `route` passes it on: its
/// value, or `fallback` when it is absent (or empty, for `||`).
pub const QueryValue = struct {
    name: []const u8,
    absent: Absent,
    /// The fallback's text, decoded as JavaScript reads it.
    fallback: []const u8,
};

/// Where one value in `route`'s result comes from in the request.
pub const RouteValue = union(enum) {
    /// Not a shape the scanner follows.
    unknown,
    /// `req.params.name`, where `name` is in the route pattern.
    path_param: []const u8,
    /// A field of the JSON request body.
    body_field: struct { field: []const u8, absent: Absent },
    /// `req.params.name`, where `name` is a `// query` of the route.
    query_param: QueryValue,
    /// `null`, or no value at all, where an id is expected.
    no_id,
};

pub const RouteTrace = struct {
    id: RouteValue,
    body: Body,

    pub const Body = union(enum) {
        unknown,
        /// The handler sees the request's body: a handler language the
        /// scanner does not follow, whose server reads the body itself
        /// (`request_shaped`). A followed `route` that returns no
        /// `data` gives `{}`: no fields.
        request,
        /// `route` built its `data`, field by field.
        fields: []const Field,
    };
    pub const Field = struct { name: []const u8, value: RouteValue };

    pub const unknown: RouteTrace = .{ .id = .unknown, .body = .unknown };

    /// What the server assumed before the scanner followed `route`:
    /// the id is the path's, the body is the request's. Still right for
    /// a handler language the scanner does not follow.
    pub const request_shaped: RouteTrace = .{ .id = .{ .path_param = "id" }, .body = .request };

    pub fn field(trace: *const RouteTrace, name: []const u8) RouteValue {
        return switch (trace.body) {
            .unknown => .unknown,
            .request => .{ .body_field = .{ .field = name, .absent = .null_value } },
            .fields => |fields| for (fields) |entry| {
                if (std.mem.eql(u8, entry.name, name)) break entry.value;
            } else .unknown,
        };
    }
};

/// Where the server takes a query parameter from. `ParamSpec` says the
/// same thing in terms of `route`'s result; this is in terms of the
/// request, which is all the server has.
pub const ServerParam = union(enum) {
    /// The path's `:id`, as 32 hex digits. A path whose `:id` is not an
    /// id matches no route (`parse.route_params_id`).
    path_id,
    path_param: []const u8,
    body_field: struct { field: []const u8, absent: Absent },
    /// Read from the request's query as the sidecar reads it
    /// (`dte/query_string.zig`).
    query_param: QueryValue,
    /// NULL: the action is given no id.
    no_id,
    literal_int: i64,
    body_json_array: struct { field: []const u8, subfield: []const u8 },
    /// The operation's time: not the request's, and not `route`'s to
    /// change, so whatever `route` does it is known.
    now,
    /// Who is asking (`ctx.visitor`, `ctx.user`): the server's, from
    /// the cookie, and not `route`'s to change, as the time.
    visitor,
    user,
};

/// How the server gets the rows an operation's prefetch asks for.
pub const PrefetchPlan = union(enum) {
    /// The server runs these queries itself, before it calls the
    /// sidecar. Empty for a prefetch that asks for nothing.
    one_trip: []const PrefetchQuery,
    /// The scanner cannot tell what the queries are; the sidecar
    /// declares them at run time. Why, for the build to say.
    two_trips: TwoTrips,
};

/// Why an operation takes two round trips: what the build could not
/// read of its prefetch. The build prints each operation that takes
/// two with its reason (`two_trips_report`), so the fallback is never
/// silent.
pub const TwoTrips = enum {
    /// A `for` loop: how many queries it makes is known when it runs.
    loop,
    /// A query whose SQL is not one SELECT written out as its first
    /// argument, which `annotation_sql.calls_check` refuses as well
    /// (`sql_not_literal`, `prefetch_sql_not_select`).
    sql_built,
    /// Of a Zig prefetch (`annotation_zig_plan.zig`): a query a branch or an
    /// early return may leave out.
    sometimes,
    /// Of a Zig prefetch: its storage is given to a function, or renamed.
    database_given,
    /// More queries than the server runs ahead of a handler.
    queries_many,
    /// A parameter that is not one the server can take from the request
    /// as it is.
    parameter,
    /// The object the prefetch returns, whose names the server's rows
    /// are given under, could not be read.
    returned_object,
    /// A parameter comes from `route` in a way the build does not
    /// follow (`server_queries`).
    route,
    /// The names the build read differ from the names the prefetch
    /// declares its queries under (`prefetch_declared`).
    keys,
};

pub const max_annotation_param_hints = 4;

pub const ParamHint = struct {
    source: enum { json_array },
    field: []const u8,
    subfield: []const u8,
};

/// A registered annotation with its source location.
pub const Annotation = struct {
    phase: Phase,
    operation: []const u8,
    file: []const u8,
    line: u32,
    /// Its file's index in the scan's files.
    file_index: u16,
    /// Its text, `[handle] .place_order`: where a diagnostic about the
    /// annotation is, and what a diagnostic under it says it is in.
    span: Span,
    /// The function under the annotation, its name and where its header
    /// and its body are in the file, which every check of the phase's
    /// code reads; or none (a `[cron]`, a skipped `[handle]`).
    binding: Binding,
    route_match: ?RouteMatch = null,
    /// A prefetch the server cannot run ahead of the sidecar, and why:
    /// its operation takes two round trips. Null: one, or not a
    /// prefetch.
    two_trips: ?TwoTrips = null,
    prefetch_queries: []const PrefetchQuery = &.{},
    /// The same queries' parameters as the server takes them from the
    /// request, one list per query. See "Following `route`" in the scanner.
    prefetch_server_queries: []const []const ServerParam = &.{},
    /// Of a Zig prefetch beside the server: what it asks as far as its own
    /// file says (`annotation_zig_plan.files_read`). `two_trips` and the two
    /// lists above follow from it and the action's route. Null: another's.
    asked: ?PrefetchPlan = null,
    /// Of a Zig route beside the server: where each value it gives comes
    /// from. Data that is not followed has no field. Null: another's.
    route_gives: ?RouteTrace = null,
    /// The names a sidecar handler's prefetch returns its queries
    /// under, in the order it makes them. One or two round trips alike.
    prefetch_keys: []const PrefetchKey = &.{},
    /// A Zig file's, whose project's Zig runs in a program of its own
    /// (`annotation_placement.zig`), or a Rust file's, which always does
    /// (`annotation_rust.zig`): a sidecar's operation to the server.
    zig_in_process: bool = false,
    param_hints: [max_annotation_param_hints]?ParamHint = .{null} ** max_annotation_param_hints,
    param_hint_count: u8 = 0,
    /// A worker's `// timeout` directive, in milliseconds. Null on every
    /// other phase; a worker without one is refused when it is read.
    timeout_ms: ?u32 = null,
    /// A worker's `// failed` directive: the operation the framework
    /// submits when a run of it fails. Null on every other phase; a
    /// worker without one is refused when it is read.
    failed: ?[]const u8 = null,
    /// Where the `// failed` directive names it, in the annotation's
    /// file. Null exactly when `failed` is.
    failed_span: ?Span = null,
    /// A cron's `// every` directive, in milliseconds. Null on every
    /// other phase; a cron without one is refused when it is read.
    every_ms: ?u32 = null,
    /// A `[route]`'s `// live` directive: a page of the operation that
    /// a browser holds open is sent again when what it read changes.
    /// False on every other phase.
    live: bool = false,
    /// A comment under the annotation was refused: a directive not
    /// written as the build reads it, or a comment that is none (which
    /// may be a mistyped one). What the annotation's directives would
    /// have said is not known, so a check that would refuse it for a
    /// directive it lacks does not: the refusal is the one error, and
    /// the build stops on it.
    directive_refused: bool = false,
};

/// An operation a worker names, and how: `failure` for its `// failed`
/// directive, else an `action.<name>(` of its body
/// (`worker_targets`). The framework submits it for a run of the worker
/// (`worker_targets_check` says what it may be).
pub const WorkerTarget = struct {
    worker: []const u8,
    operation: []const u8,
    failure: bool,
    /// Where the worker names it, in the worker's file: its `// failed`
    /// directive's name, or the name of its call.
    site: Span,
};

/// Per-operation status extraction result. `statuses` is a list in the
/// scan's allocator (an arena, in the build), of names that are slices
/// of the handler file's content, which the file records keep.
pub const OperationStatuses = struct {
    operation: []const u8,
    statuses: []const []const u8,
    /// Where the `[handle]` names each, in its file: read once the build
    /// has no error (`compile_facts_scan.statuses_place`), and empty before.
    places: []const Span = &.{},
};

/// What an operation's number is stored as: in the generated enum, in
/// a WAL entry, in a frame.
pub const OperationValue = u16;

/// The number of `root`, which is no action.
pub const registry_value_root = 0;

/// One operation of the project: its registry entry plus what the scan
/// derived about it.
pub const OperationEntry = struct {
    name: []const u8,
    value: OperationValue,
    /// False only when the scanned `[handle]` provably cannot write. An
    /// operation with no scanned handler (deleted, or served by another
    /// handler set) has nothing to prove it, so it stays a write.
    mutation: bool = true,
    /// The scan holds a `[worker]` phase for it: it is run for a
    /// worker dispatch, never by a request.
    worker: bool = false,
    /// A worker names it (`WorkerTarget`): the framework submits it for
    /// a run of that worker, and it is a mutation whatever its handle
    /// writes, so its commit is in the log with the run it records.
    submitted: bool = false,
};

/// A worker's timeout: its directive's. A worker that has none is
/// refused when it is read (`file_scan`), and nothing is emitted for a
/// scan with an error.
pub fn worker_timeout_ms(ann: Annotation) u32 {
    assert(ann.phase == .worker);
    return ann.timeout_ms.?;
}

/// Lowercase letters, digits and `_`, not beginning with a digit, and
/// at most `name_bytes_max` long: what an operation's and a status's
/// name is.
pub fn snake_case_valid(name: []const u8) bool {
    if (name.len == 0) return false;
    if (name.len > name_bytes_max) return false;
    if (std.ascii.isDigit(name[0])) return false;
    for (name) |char| {
        if (!std.ascii.isLower(char) and !std.ascii.isDigit(char) and char != '_') return false;
    }
    return true;
}

/// The names of `snake_case_valid` that cannot be a status's: what the
/// generated list of them declares beside the names (`emit_status_enum`),
/// and `_`, which is Zig's for no name.
pub fn status_name_reserved(name: []const u8) bool {
    return std.mem.eql(u8, name, "_") or std.mem.eql(u8, name, "from_string");
}

pub fn string_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Where the handlers of a file run, by its language, when nothing else is
/// said of it (`Annotation.zig_in_process`). The path is of a file that was
/// scanned, and each language's adapter in the scanner holds this to its own.
pub fn runtime_of(path: []const u8) Runtime {
    return runtime_known(path) orelse unreachable;
}

/// The same of a path that may be of no language that has handlers.
pub fn runtime_known(path: []const u8) ?Runtime {
    for ([_][]const u8{ ".zig", ".rs" }) |extension| {
        if (std.mem.endsWith(u8, path, extension)) return .native;
    }
    for ([_][]const u8{ ".ts", ".js" }) |extension| {
        if (std.mem.endsWith(u8, path, extension)) return .sidecar;
    }
    return null;
}
