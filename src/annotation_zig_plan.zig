//! Whether the server may read the rows of a Zig action before it calls the
//! program beside it, so that the request takes one trip: what
//! `prefetch_plan` and `route_trace_ts` (`annotation_scanner.zig`) decide
//! for a TypeScript action, read from Zig with the standard library's
//! parser.
//!
//! One trip needs every query to be asked every time, its SQL written out,
//! and its parameters ones the server has: `ctx.id`, `ctx.data.<field>`,
//! `ctx.now`, `ctx.visitor`, `ctx.user` or a whole number. Anything else is
//! two trips, with why (`TwoTrips`), which the build says.
//!
//! It is a prediction. The adapter runs the prefetch with what the route
//! gave, compares what it binds with what the server bound, and refuses the
//! rows when they differ (`params_match`, `packages/zig/src/adapter.zig`),
//! so a parameter read wrongly here costs a trip and not a wrong answer.
//! The SQL is not compared, nor is a query of no parameters missed: a query
//! whose text, or whose being asked at all, is in doubt is never planned.

const std = @import("std");
const assert = std.debug.assert;
const Ast = std.zig.Ast;
const Node = Ast.Node;

const zig_phases = @import("annotation_zig_phases.zig");
const protocol = @import("dte/protocol.zig");
const scanner = @import("annotation_scanner.zig");
const sql = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const ParamSpec = scanner.ParamSpec;
const PrefetchKey = @import("annotation_body_checks.zig").PrefetchKey;
const PrefetchPlan = scanner.PrefetchPlan;
const PrefetchQuery = scanner.PrefetchQuery;
const RouteTrace = scanner.RouteTrace;
const RouteValue = scanner.RouteValue;
const Error = error{OutOfMemory};

/// Decide for every prefetch in Zig that runs beside the server. One the
/// build refuses for its shape is left as it is: nothing is generated.
pub fn plans_set(
    arena: std.mem.Allocator,
    annotations: []Annotation,
    files: []const scanner.CodeRecord,
) Error!void {
    try files_read(arena, annotations, files);
    try plans_join(arena, annotations);
}

/// What each Zig file says of its own prefetches and routes beside the
/// server: what the one asks, and where the other takes its values from.
/// An action's two may be in two files, so neither looks at the other.
pub fn files_read(
    arena: std.mem.Allocator,
    annotations: []Annotation,
    files: []const scanner.CodeRecord,
) Error!void {
    for (annotations) |*ann| {
        assert(ann.asked == null);
        assert(ann.route_gives == null);
        if (!ann.zig_in_process or ann.binding != .function) continue;
        // Another language's that runs beside the server is read by its own.
        if (!std.mem.endsWith(u8, ann.file, ".zig")) continue;
        const file = files[ann.file_index];
        assert(std.mem.eql(u8, file.path, ann.file));
        switch (ann.phase) {
            .prefetch => ann.asked = try prefetch_plan(arena, ann, file.code),
            .translate => {
                var trace = try route_trace(arena, ann, file.code);
                // Of data that is not followed no field is known, as of one
                // that has none: no parameter is taken from either.
                if (trace.body == .unknown) trace.body = .{ .fields = &.{} };
                ann.route_gives = trace;
            },
            .execute, .render, .worker, .cron => {},
        }
    }
}

/// Decide from what the files said (`files_read`), and from nothing else:
/// one trip, when the server can take every parameter that the prefetch
/// asks with from where the action's route takes it.
pub fn plans_join(arena: std.mem.Allocator, annotations: []Annotation) Error!void {
    for (annotations) |*prefetch| {
        const asked = prefetch.asked orelse continue;
        assert(prefetch.phase == .prefetch);
        assert(prefetch.two_trips == null);
        assert(prefetch.prefetch_queries.len == 0);
        assert(prefetch.prefetch_server_queries.len == 0);
        switch (asked) {
            .two_trips => |why| {
                // These two are no prefetch's own.
                assert(why != .route);
                assert(why != .keys);
                prefetch.two_trips = why;
            },
            .one_trip => |queries| {
                const trace = route_trace_for(annotations, prefetch.operation);
                if (scanner.server_queries(arena, queries, &trace)) |for_server| {
                    prefetch.prefetch_queries = queries;
                    prefetch.prefetch_server_queries = for_server;
                } else {
                    prefetch.two_trips = .route;
                }
            },
        }
    }
}

// =====================================================================
// The prefetch
// =====================================================================

/// The queries of a prefetch, in the order of the fields of its struct
/// (`prefetch_keys`), which is the order the adapter reads their rows in,
/// whatever order the code asks them in.
fn prefetch_plan(
    arena: std.mem.Allocator,
    prefetch: *const Annotation,
    source: []const u8,
) Error!PrefetchPlan {
    const tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    const unread: PrefetchPlan = .{ .two_trips = .returned_object };
    if (tree.errors.len > 0) return unread;
    const start = prefetch.binding.function.body.start;
    const declaration = zig_phases.function_find(&tree, start) orelse return unread;
    const storage = zig_phases.parameter_named(&tree, declaration, 1) orelse "_";
    const reader: PrefetchReader = .{
        .arena = arena,
        .tree = &tree,
        .body = tree.nodes.items(.data)[declaration].rhs,
        .ctx = zig_phases.parameter_named(&tree, declaration, 0) orelse "_",
        .storage = storage,
    };
    const keys = prefetch.prefetch_keys;
    const calls = switch (reader.calls_count()) {
        .calls => |calls| calls,
        .two_trips => |why| return .{ .two_trips = why },
    };
    // A field no query fills does not compile.
    if (calls == 0) return if (keys.len == 0) .{ .one_trip = &.{} } else unread;
    if (calls > scanner.max_prefetch_queries) return .{ .two_trips = .queries_many };

    const fields = reader.fields_returned() orelse return .{ .two_trips = .sometimes };
    const queries = try arena.alloc(PrefetchQuery, keys.len);
    for (keys, queries) |key, *query| {
        const given = for (fields) |field| {
            // `.item = ...`: the name is two tokens before its value.
            const name = tree.tokenSlice(tree.firstToken(field) - 2);
            if (std.mem.eql(u8, name, key.key)) break field;
        } else return unread;
        const call = reader.query_always(given) orelse return .{ .two_trips = .sometimes };
        query.* = switch (try reader.query_read(call, key)) {
            .query => |read| read,
            .two_trips => |why| return .{ .two_trips = why },
        };
    }
    // One more is a query whose rows no field takes: the adapter refuses it.
    if (calls != keys.len) return unread;
    return .{ .one_trip = queries };
}

const PrefetchReader = struct {
    arena: std.mem.Allocator,
    tree: *const Ast,
    /// The function's block.
    body: Node.Index,
    ctx: []const u8,
    storage: []const u8,

    /// How many times the body asks the database, when all it does with it is
    /// ask, and never in a loop.
    fn calls_count(reader: *const PrefetchReader) union(enum) {
        calls: u32,
        two_trips: scanner.TwoTrips,
    } {
        const tree = reader.tree;
        if (std.mem.eql(u8, reader.storage, "_")) return .{ .calls = 0 };
        var calls: u32 = 0;
        var named: u32 = 0;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            const node: Node.Index = @intCast(index);
            if (tag == .identifier) {
                const token = tree.nodes.items(.main_token)[node];
                if (!zig_phases.token_within(tree, token, reader.body)) continue;
                if (std.mem.eql(u8, tree.tokenSlice(token), reader.storage)) named += 1;
                continue;
            }
            if (reader.query_mode(node) == null) continue;
            if (!zig_phases.token_within(tree, tree.firstToken(node), reader.body)) continue;
            if (reader.loop_holds(node)) return .{ .two_trips = .loop };
            calls += 1;
        }
        // Each call names it once, and so does whatever else is done with it.
        assert(named >= calls);
        if (named > calls) return .{ .two_trips = .database_given };
        return .{ .calls = calls };
    }

    fn loop_holds(reader: *const PrefetchReader, node: Node.Index) bool {
        const tree = reader.tree;
        const token = tree.firstToken(node);
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            switch (tag) {
                .@"while", .while_simple, .while_cont, .@"for", .for_simple => {},
                else => continue,
            }
            const loop: Node.Index = @intCast(index);
            if (!zig_phases.token_within(tree, tree.firstToken(loop), reader.body)) continue;
            if (zig_phases.token_within(tree, token, loop)) return true;
        }
        return false;
    }

    /// The read `node` is a call of: null when it is none.
    fn query_mode(
        reader: *const PrefetchReader,
        node: Node.Index,
    ) ?@FieldType(PrefetchQuery, "mode") {
        var buffer: [1]Node.Index = undefined;
        const call = reader.tree.fullCall(&buffer, node) orelse return null;
        const function = call.ast.fn_expr;
        if (zig_phases.method_is(reader.tree, function, reader.storage, "query")) return .query;
        if (zig_phases.method_is(reader.tree, function, reader.storage, "query_all")) {
            return .query_all;
        }
        return null;
    }

    /// The values of the struct the prefetch returns, when it returns in one
    /// place, its last statement: an earlier return is a way past a query.
    fn fields_returned(reader: *const PrefetchReader) ?[]const Node.Index {
        const tree = reader.tree;
        const last = reader.statements().getLastOrNull() orelse return null;
        if (tree.nodes.items(.tag)[last] != .@"return") return null;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            if (tag != .@"return" or index == last) continue;
            const token = tree.nodes.items(.main_token)[index];
            if (zig_phases.token_within(tree, token, reader.body)) return null;
        }
        const value = tree.nodes.items(.data)[last].lhs;
        if (value == 0) return null;
        var buffer: [2]Node.Index = undefined;
        const given = tree.fullStructInit(&buffer, value) orelse return null;
        // `fields` may be of the buffer.
        return reader.arena.dupe(Node.Index, given.ast.fields) catch null;
    }

    /// The statements of the function's own block.
    fn statements(reader: *const PrefetchReader) std.ArrayListUnmanaged(Node.Index) {
        const data = reader.tree.nodes.items(.data)[reader.body];
        var list: std.ArrayListUnmanaged(Node.Index) = .empty;
        switch (reader.tree.nodes.items(.tag)[reader.body]) {
            .block_two, .block_two_semicolon => for ([_]Node.Index{ data.lhs, data.rhs }) |one| {
                if (one != 0) list.append(reader.arena, one) catch return .empty;
            },
            .block, .block_semicolon => {
                const all = reader.tree.extra_data[data.lhs..data.rhs];
                list.appendSlice(reader.arena, all) catch return .empty;
            },
            else => unreachable,
        }
        return list;
    }

    /// The query a field is given, when it is asked on every way through the
    /// function: at the field itself, or as a constant that is a statement
    /// of the function's own block.
    fn query_always(reader: *const PrefetchReader, given: Node.Index) ?Node.Index {
        const tree = reader.tree;
        if (reader.query_mode(given) != null) return given;
        if (tree.nodes.items(.tag)[given] != .identifier) return null;
        for (reader.statements().items) |statement| {
            const variable = tree.fullVarDecl(statement) orelse continue;
            if (tree.tokens.items(.tag)[variable.ast.mut_token] != .keyword_const) continue;
            const name = tree.tokenSlice(variable.ast.mut_token + 1);
            if (!std.mem.eql(u8, name, tree.getNodeSource(given))) continue;
            const query = variable.ast.init_node;
            return if (reader.query_mode(query) != null) query else null;
        }
        return null;
    }

    fn query_read(
        reader: *const PrefetchReader,
        node: Node.Index,
        key: PrefetchKey,
    ) Error!union(enum) { query: PrefetchQuery, two_trips: scanner.TwoTrips } {
        const tree = reader.tree;
        var buffer: [1]Node.Index = undefined;
        const arguments = tree.fullCall(&buffer, node).?.ast.params;
        const mode = reader.query_mode(node).?;
        // The row's type is before the SQL, and a list's most rows
        // (`packages/zig/src/storage.zig`).
        const place: u32 = if (mode == .query) 1 else 2;
        // Of another shape: the compiler says so.
        if (arguments.len != place + 2) return .{ .two_trips = .sql_built };

        const text = try zig_phases.text_read(reader.arena, tree, arguments[place], 0) orelse
            return .{ .two_trips = .sql_built };
        if (text.len > protocol.sql_max) return .{ .two_trips = .sql_built };
        if (sql.statement_read(text).verb != .select) return .{ .two_trips = .sql_built };

        const list = arguments[place + 1];
        var pair: [2]Node.Index = undefined;
        const values: []const Node.Index = if (tree.fullArrayInit(&pair, list)) |array|
            array.ast.elements
        else if (std.mem.eql(u8, tree.getNodeSource(list), ".{}"))
            &.{}
        else
            return .{ .two_trips = .parameter };
        if (values.len > scanner.max_prefetch_params) return .{ .two_trips = .parameter };
        const params = try reader.arena.alloc(ParamSpec, values.len);
        for (values, params) |value, *param| {
            param.* = reader.param_read(value) orelse return .{ .two_trips = .parameter };
        }
        return .{ .query = .{ .sql = text, .mode = mode, .params = params, .key = key.key } };
    }

    /// A parameter that is the server's to give, as it is. `ctx.id.?` is the
    /// same value as `ctx.id`, or the action fails on one trip as on two.
    fn param_read(reader: *const PrefetchReader, node: Node.Index) ?ParamSpec {
        const tree = reader.tree;
        if (integer_read(tree, node)) |number| {
            return .{ .source = .literal_int, .field = "", .int_val = number };
        }
        const data = tree.nodes.items(.data)[node];
        switch (tree.nodes.items(.tag)[node]) {
            .unwrap_optional => {
                if (tree.nodes.items(.tag)[data.lhs] != .field_access) return null;
                return reader.param_read(data.lhs);
            },
            .field_access => {},
            else => return null,
        }
        if (zig_phases.method_is(tree, data.lhs, reader.ctx, "data")) {
            const field = tree.tokenSlice(data.rhs);
            return .{ .source = .body_field, .field = field, .int_val = 0 };
        }
        const sources = [_]struct { []const u8, @FieldType(ParamSpec, "source") }{
            .{ "id", .id },
            .{ "now", .now },
            .{ "visitor", .visitor },
            .{ "user", .user },
        };
        for (sources) |known| {
            const name, const source = known;
            if (!zig_phases.method_is(tree, node, reader.ctx, name)) continue;
            return .{ .source = source, .field = "", .int_val = 0 };
        }
        return null;
    }
};

/// A whole number written out, or a constant of the file that is one.
fn integer_read(tree: *const Ast, node: Node.Index) ?i64 {
    const number = switch (tree.nodes.items(.tag)[node]) {
        .number_literal => node,
        .identifier => constant_find(tree, tree.rootDecls(), tree.getNodeSource(node)) orelse
            return null,
        else => return null,
    };
    if (tree.nodes.items(.tag)[number] != .number_literal) return null;
    return std.fmt.parseInt(i64, tree.getNodeSource(number), 0) catch null;
}

/// The value of the `const <name>` among `declarations`.
fn constant_find(
    tree: *const Ast,
    declarations: []const Node.Index,
    name: []const u8,
) ?Node.Index {
    for (declarations) |declaration| {
        const variable = tree.fullVarDecl(declaration) orelse continue;
        if (!std.mem.eql(u8, tree.tokenSlice(variable.ast.mut_token + 1), name)) continue;
        if (tree.tokens.items(.tag)[variable.ast.mut_token] != .keyword_const) return null;
        return if (variable.ast.init_node == 0) null else variable.ast.init_node;
    }
    return null;
}

// =====================================================================
// The route
// =====================================================================

/// What the action's route gives: unknown for one that no Zig file beside
/// the server has.
fn route_trace_for(annotations: []const Annotation, operation: []const u8) RouteTrace {
    const route = for (annotations) |*ann| {
        if (ann.phase == .translate and std.mem.eql(u8, ann.operation, operation)) break ann;
    } else return RouteTrace.unknown;
    return route.route_gives orelse RouteTrace.unknown;
}

/// Where a Zig route takes its id and its data from in the request.
///
/// Followed: one `t.Message.init(.action, id, data)` returned, every other
/// return `null`. A value is `params.get("name")`, `orelse` a text or a
/// return; `if (text.len > 0) text else "other"`; a field of the body read by
/// `std.json.parseFromSliceLeaky` (or `parseFromSlice`); or a constant that
/// is one of those. The data is a struct written out, or the body as read.
fn route_trace(
    arena: std.mem.Allocator,
    route: *const Annotation,
    source: []const u8,
) Error!RouteTrace {
    const match = route.route_match orelse return RouteTrace.unknown;
    const tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    if (tree.errors.len > 0) return RouteTrace.unknown;
    const start = route.binding.function.body.start;
    const declaration = zig_phases.function_find(&tree, start) orelse return RouteTrace.unknown;
    const follow: RouteFollow = .{
        .arena = arena,
        .tree = &tree,
        .block = tree.nodes.items(.data)[declaration].rhs,
        .params = zig_phases.parameter_named(&tree, declaration, 0) orelse "_",
        .request_body = zig_phases.parameter_named(&tree, declaration, 1) orelse "_",
        .path_params = scanner.pattern_path_params(arena, match.pattern),
        .query_params = match.query_params,
    };
    const message = follow.message() orelse return RouteTrace.unknown;
    const id: RouteValue = if (std.mem.eql(u8, tree.getNodeSource(message.id), "null"))
        .no_id
    else switch (try follow.value(message.id, 0)) {
        // `ctx.id` is the id the text says, and a text can say it with
        // dashes: an address's the server reads too, and no other.
        .path_param => |name| .{ .path_param = name },
        else => .unknown,
    };
    const fields = try follow.data_fields(message.data) orelse
        return .{ .id = id, .body = .unknown };
    return .{ .id = id, .body = .{ .fields = fields } };
}

const RouteFollow = struct {
    arena: std.mem.Allocator,
    tree: *const Ast,
    block: Node.Index,
    params: []const u8,
    request_body: []const u8,
    path_params: []const []const u8,
    query_params: []const []const u8,

    /// How many constants may name one another before the value itself. It
    /// bounds the calls of `value`.
    const depth_max = 8;

    const Parsed = struct { type: Ast.full.ContainerDecl, whole: bool };

    /// What the one message the route returns is made of.
    fn message(follow: *const RouteFollow) ?struct { id: Node.Index, data: Node.Index } {
        const tree = follow.tree;
        var made: ?Node.Index = null;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            if (tag != .@"return") continue;
            const token = tree.nodes.items(.main_token)[index];
            if (!zig_phases.token_within(tree, token, follow.block)) continue;
            const given = tree.nodes.items(.data)[index].lhs;
            if (given == 0) return null;
            if (std.mem.eql(u8, tree.getNodeSource(given), "null")) continue;
            if (made != null) return null;
            made = given;
        }
        var buffer: [1]Node.Index = undefined;
        const call = tree.fullCall(&buffer, made orelse return null) orelse return null;
        if (!std.mem.endsWith(u8, tree.getNodeSource(call.ast.fn_expr), "Message.init")) {
            return null;
        }
        if (call.ast.params.len != 3) return null;
        return .{ .id = call.ast.params[1], .data = call.ast.params[2] };
    }

    /// The fields of the data, each with where it comes from. Null when the
    /// data is not written out here.
    fn data_fields(follow: *const RouteFollow, node: Node.Index) Error!?[]const RouteTrace.Field {
        const tree = follow.tree;
        var fields: std.ArrayListUnmanaged(RouteTrace.Field) = .empty;
        if (try follow.parsed(node)) |body| {
            if (!body.whole) return null;
            for (body.type.ast.members) |member| {
                const field = tree.fullContainerField(member) orelse continue;
                const name = tree.tokenSlice(field.ast.main_token);
                try fields.append(follow.arena, .{
                    .name = name,
                    .value = body_field(tree, &body.type, name),
                });
            }
            return fields.items;
        }
        var buffer: [2]Node.Index = undefined;
        const given = tree.fullStructInit(&buffer, node) orelse return null;
        for (given.ast.fields) |field| {
            try fields.append(follow.arena, .{
                .name = tree.tokenSlice(tree.firstToken(field) - 2),
                .value = try follow.value(field, 0),
            });
        }
        return fields.items;
    }

    fn value(follow: *const RouteFollow, node: Node.Index, depth: u8) Error!RouteValue {
        if (depth == depth_max) return .unknown;
        const tree = follow.tree;
        const data = tree.nodes.items(.data)[node];
        switch (tree.nodes.items(.tag)[node]) {
            .grouped_expression => return follow.value(data.lhs, depth + 1),
            .identifier => {
                const given = follow.constant(tree.getNodeSource(node)) orelse return .unknown;
                return follow.value(given, depth + 1);
            },
            .call_one, .call_one_comma => {
                var buffer: [1]Node.Index = undefined;
                const call = tree.fullCall(&buffer, node).?;
                if (!zig_phases.method_is(tree, call.ast.fn_expr, follow.params, "get")) {
                    return .unknown;
                }
                if (call.ast.params.len != 1) return .unknown;
                const name = try zig_phases.text_read(follow.arena, tree, call.ast.params[0], 0);
                // Followed only when it is a name that the file's comments give.
                return follow.param_value(name orelse return .unknown);
            },
            .@"orelse" => {
                const source = try follow.value(data.lhs, depth + 1);
                // The action does not run without it.
                if (tree.nodes.items(.tag)[data.rhs] == .@"return") return source;
                const text = try follow.fallback_read(data.rhs) orelse return .unknown;
                return or_else(source, text);
            },
            .@"if" => return follow.value_if(tree.fullIf(node).?, depth),
            .field_access => {
                const body = try follow.parsed(data.lhs) orelse return .unknown;
                if (!body.whole) return .unknown;
                return body_field(tree, &body.type, tree.tokenSlice(data.rhs));
            },
            else => return .unknown,
        }
    }

    /// `if (text.len > 0) text else "other"`: the other when the text is
    /// absent or empty.
    fn value_if(follow: *const RouteFollow, given: Ast.full.If, depth: u8) Error!RouteValue {
        const tree = follow.tree;
        if (given.payload_token != null or given.error_token != null) return .unknown;
        if (tree.nodes.items(.tag)[given.ast.then_expr] != .identifier) return .unknown;
        const name = tree.getNodeSource(given.ast.then_expr);
        const condition = given.ast.cond_expr;
        if (tree.nodes.items(.tag)[condition] != .greater_than) return .unknown;
        const sides = tree.nodes.items(.data)[condition];
        if (!zig_phases.method_is(tree, sides.lhs, name, "len")) return .unknown;
        if (!std.mem.eql(u8, tree.getNodeSource(sides.rhs), "0")) return .unknown;
        const other = try follow.fallback_read(given.ast.else_expr) orelse return .unknown;

        const source = try follow.value(given.ast.then_expr, depth + 1);
        if (source != .query_param) return .unknown;
        switch (source.query_param.absent) {
            // A route that returned when it was absent.
            .null_value => {},
            .fallback => if (source.query_param.fallback.len > 0) return .unknown,
            .empty, .fallback_or_empty => return .unknown,
        }
        return .{ .query_param = .{
            .name = source.query_param.name,
            .absent = .fallback_or_empty,
            .fallback = other,
        } };
    }

    /// The text taken when there is none. One that an escape makes other than
    /// UTF-8 (`\xff`) is not followed: the facts, which are JSON, cannot hold
    /// it (`compile_facts_scan.round`).
    fn fallback_read(follow: *const RouteFollow, node: Node.Index) Error!?[]const u8 {
        const text = try zig_phases.text_read(follow.arena, follow.tree, node, 0) orelse
            return null;
        return if (std.unicode.utf8ValidateSlice(text)) text else null;
    }

    fn param_value(follow: *const RouteFollow, name: []const u8) RouteValue {
        const path = for (follow.path_params) |path_name| {
            if (std.mem.eql(u8, path_name, name)) break true;
        } else false;
        const query = for (follow.query_params) |query_name| {
            if (std.mem.eql(u8, query_name, name)) break true;
        } else false;
        if (path == query) return .unknown;
        if (path) return .{ .path_param = name };
        return .{ .query_param = .{ .name = name, .absent = .null_value, .fallback = "" } };
    }

    /// The value with `orelse "text"` after it.
    fn or_else(source: RouteValue, text: []const u8) RouteValue {
        switch (source) {
            .unknown, .no_id => return .unknown,
            // A path's is always there.
            .path_param => return source,
            .body_field => |field| {
                if (field.absent != .null_value or text.len > 0) return .unknown;
                return .{ .body_field = .{ .field = field.field, .absent = .empty } };
            },
            .query_param => |query| {
                if (query.absent != .null_value) return .unknown;
                return .{ .query_param = .{
                    .name = query.name,
                    .absent = .fallback,
                    .fallback = text,
                } };
            },
        }
    }

    /// The type `node` was read as from the request's body, when it names the
    /// constant it was read into: `whole` when it is the value, and not what
    /// `parseFromSlice` gives, whose `.value` is.
    fn parsed(follow: *const RouteFollow, node: Node.Index) Error!?Parsed {
        const tree = follow.tree;
        switch (tree.nodes.items(.tag)[node]) {
            .identifier => {},
            .field_access => {
                const data = tree.nodes.items(.data)[node];
                if (!std.mem.eql(u8, tree.tokenSlice(data.rhs), "value")) return null;
                if (tree.nodes.items(.tag)[data.lhs] != .identifier) return null;
                const given = try follow.parsed(data.lhs) orelse return null;
                return if (given.whole) null else .{ .type = given.type, .whole = true };
            },
            else => return null,
        }
        const given = follow.constant(tree.getNodeSource(node)) orelse return null;
        if (tree.nodes.items(.tag)[given] != .@"catch") return null;
        const caught = tree.nodes.items(.data)[given];
        if (tree.nodes.items(.tag)[caught.rhs] != .@"return") return null;
        var buffer: [1]Node.Index = undefined;
        const call = tree.fullCall(&buffer, caught.lhs) orelse return null;
        if (call.ast.params.len != 4) return null;
        const function = tree.getNodeSource(call.ast.fn_expr);
        const whole = std.mem.eql(u8, function, "std.json.parseFromSliceLeaky");
        if (!whole and !std.mem.eql(u8, function, "std.json.parseFromSlice")) return null;
        if (!std.mem.eql(u8, tree.getNodeSource(call.ast.params[2]), follow.request_body)) {
            return null;
        }
        const name = tree.getNodeSource(call.ast.params[0]);
        const declared = follow.constant(name) orelse
            constant_find(tree, tree.rootDecls(), name) orelse return null;
        // A container's members may be of the buffer it is read into.
        const room = try follow.arena.create([2]Node.Index);
        const container = tree.fullContainerDecl(room, declared) orelse return null;
        return .{ .type = container, .whole = whole };
    }

    /// The value of a constant of the function. Null when it is not one, or
    /// when two places of the function have one of the name.
    fn constant(follow: *const RouteFollow, name: []const u8) ?Node.Index {
        const tree = follow.tree;
        var found: ?Node.Index = null;
        for (0..tree.nodes.len) |index| {
            const node: Node.Index = @intCast(index);
            const variable = tree.fullVarDecl(node) orelse continue;
            if (!zig_phases.token_within(tree, variable.ast.mut_token, follow.block)) continue;
            if (!std.mem.eql(u8, tree.tokenSlice(variable.ast.mut_token + 1), name)) continue;
            if (found != null or variable.ast.init_node == 0) return null;
            if (tree.tokens.items(.tag)[variable.ast.mut_token] != .keyword_const) return null;
            found = variable.ast.init_node;
        }
        return found;
    }
};

/// A field of the body, as the server reads it: a text. One that is another
/// type, that the route may write on, or whose default is some text, is not
/// what the server would read.
fn body_field(
    tree: *const Ast,
    parsed: *const Ast.full.ContainerDecl,
    name: []const u8,
) RouteValue {
    const field = for (parsed.ast.members) |member| {
        const field = tree.fullContainerField(member) orelse continue;
        if (std.mem.eql(u8, tree.tokenSlice(field.ast.main_token), name)) break field;
    } else return .unknown;
    if (field.ast.type_expr == 0) return .unknown;
    const written = tree.getNodeSource(field.ast.type_expr);
    if (!std.mem.eql(u8, std.mem.trimLeft(u8, written, "?"), "[]const u8")) return .unknown;
    const default = if (field.ast.value_expr == 0)
        "null"
    else
        tree.getNodeSource(field.ast.value_expr);
    if (std.mem.eql(u8, default, "null")) {
        return .{ .body_field = .{ .field = name, .absent = .null_value } };
    }
    if (std.mem.eql(u8, default, "\"\"")) {
        return .{ .body_field = .{ .field = name, .absent = .empty } };
    }
    return .unknown;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// The prefetch of a file, planned with its route.
fn planned(arena: std.mem.Allocator, source: []const u8) !Annotation {
    var diagnostics: @import("build_diagnostic.zig").List = .{};
    var phases = std.ArrayList(Annotation).init(arena);
    const errors = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.zig", &phases);
    try testing.expectEqual(0, errors);
    for (phases.items) |*phase| {
        phase.zig_in_process = true;
        if (phase.phase != .prefetch) continue;
        const header = phase.binding.function.header.text(source);
        const keys = try @import("annotation_placement.zig").prefetch_keys_read(
            arena,
            source,
            header,
        );
        phase.prefetch_keys = keys.keys;
    }
    try plans_set(arena, phases.items, &.{.{ .path = "src/a.zig", .code = source }});
    return for (phases.items) |phase| {
        if (phase.phase == .prefetch) break phase;
    } else unreachable;
}

const file_end =
    \\
    \\const Row = struct { name: []const u8 };
    \\pub const Prefetch = struct { one: ?Row, many: []const Row };
    \\pub const One = struct { one: ?Row };
    \\const text = "SELECT name FROM a WHERE b = ?1";
    \\const shown = 20;
    \\const Body = struct {
    \\    name: []const u8, note: ?[]const u8 = null, end: []const u8 = "",
    \\    count: u32, other: []const u8 = "x", changed: []u8,
    \\};
    \\
;

const route_start = "// [route] .get_a\n// match GET /items/:id/:part\n// query q\n" ++
    "pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {\n";

const route_plain = route_start ++ "    return t.Message.init(.get_a, params.get(\"id\"), " ++
    "Data{ .q = params.get(\"q\") });\n}\n";

fn prefetch_expect(comptime body: []const u8, expected: ?scanner.TwoTrips) !void {
    errdefer std.debug.print("of:\n{s}\n", .{body});
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const source = route_plain ++ "// [prefetch] .get_a\n" ++
        "pub fn prefetch(ctx: R, storage: *t.Storage) t.Queries(One) {\n" ++ body ++ "\n}\n" ++
        file_end;
    const prefetch = try planned(arena_state.allocator(), source);
    try testing.expectEqual(expected, prefetch.two_trips);
    const queries: usize = if (expected == null) 1 else 0;
    try testing.expectEqual(queries, prefetch.prefetch_queries.len);
    try testing.expectEqual(queries, prefetch.prefetch_server_queries.len);
}

test "plan: the queries in the order of the struct, whatever order they are asked in" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const prefetch = try planned(arena_state.allocator(), route_plain ++
        \\// [prefetch] .get_a
        \\pub fn prefetch(ctx: R, storage: *t.Storage) t.Queries(Prefetch) {
        \\    if (ctx.data.q) |q| assert(q.len < 10);
        \\    const many = storage.query_all(Row, 20,
        \\        \\SELECT name FROM a
        \\        \\ WHERE b = ?1 AND c < ?2 LIMIT ?3
        \\    , .{ ctx.data.q.?, ctx.now, shown });
        \\    return .{ .many = many, .one = storage.query(Row, text, .{ctx.id}) };
        \\}
    ++ file_end);
    try testing.expectEqual(null, prefetch.two_trips);
    try testing.expectEqualDeep(@as([]const PrefetchQuery, &.{
        .{ .sql = "SELECT name FROM a WHERE b = ?1", .mode = .query, .key = "one", .params = &.{
            .{ .source = .id, .field = "", .int_val = 0 },
        } },
        .{
            .sql = "SELECT name FROM a\n WHERE b = ?1 AND c < ?2 LIMIT ?3",
            .mode = .query_all,
            .key = "many",
            .params = &.{
                .{ .source = .body_field, .field = "q", .int_val = 0 },
                .{ .source = .now, .field = "", .int_val = 0 },
                .{ .source = .literal_int, .field = "", .int_val = 20 },
            },
        },
    }), prefetch.prefetch_queries);
    try testing.expectEqualDeep(@as([]const []const scanner.ServerParam, &.{
        &.{.path_id},
        &.{
            .{ .query_param = .{ .name = "q", .absent = .null_value, .fallback = "" } },
            .now,
            .{ .literal_int = 20 },
        },
    }), prefetch.prefetch_server_queries);
}

test "plan: a query that is not always asked is never planned" {
    const query = "storage.query(Row, text, .{ctx.id})";
    try prefetch_expect("return .{ .one = " ++ query ++ " };", null);
    try prefetch_expect("const a = " ++ query ++ ";\nreturn .{ .one = a };", null);
    // What is in a branch beside the query is the action's own.
    try prefetch_expect("if (ctx.late) _ = ctx.random.id(\"\");\nreturn .{ .one = " ++ query ++
        " };", null);
    inline for (.{
        "return .{ .one = if (ctx.late) " ++ query ++ " else " ++ query ++ " };",
        "return if (ctx.late) .{ .one = " ++ query ++ " } else .{ .one = other };",
        "if (ctx.late) return other;\nreturn .{ .one = " ++ query ++ " };",
        "if (ctx.late) return .{ .one = " ++ query ++ " };\nreturn .{ .one = " ++ query ++ " };",
        "const a = switch (ctx.b) { .c => " ++ query ++ ", .d => other };\n" ++
            "return .{ .one = a };",
        "const a = made() orelse return other;\n_ = a;\nreturn .{ .one = " ++ query ++ " };",
        "var a = " ++ query ++ ";\nif (ctx.late) a = other;\nreturn .{ .one = a };",
        "const a = a: { break :a " ++ query ++ "; };\nreturn .{ .one = a };",
        "const made: t.Queries(One) = .{ .one = " ++ query ++ " };\nreturn made;",
    }) |body| try prefetch_expect(body, .sometimes);
    inline for (.{
        "for (ctx.data.ids) |id| _ = storage.query(Row, text, .{id});\nreturn .{ .one = a };",
        "while (true) { return .{ .one = " ++ query ++ " }; }",
    }) |body| try prefetch_expect(body, .loop);
    inline for (.{
        "return .{ .one = asked(storage, ctx) };",
        "const db = storage;\nreturn .{ .one = db.query(Row, text, .{ctx.id}) };",
        "_ = other(storage);\nreturn .{ .one = " ++ query ++ " };",
    }) |body| try prefetch_expect(body, .database_given);
    // One whose rows nothing takes.
    try prefetch_expect(
        "_ = " ++ query ++ ";\nreturn .{ .one = " ++ query ++ " };",
        .returned_object,
    );
}

test "plan: the SQL is one SELECT written out, and a parameter one the server has" {
    inline for (.{
        "\"SELECT 1 WHERE ?1 = ?1\"",                "\"SELECT 1 \" ++ \"WHERE ?1\"", "text",
        "\"WITH a AS (SELECT 1) SELECT ?1 FROM a\"",
    }) |given| {
        try prefetch_expect("return .{ .one = storage.query(Row, " ++ given ++
            ", .{ctx.id}) };", null);
    }
    inline for (.{
        "made(1)",
        "Other.text",
        "\"SELECT \" ++ ctx.data.column",
        "\"DELETE FROM a\"",
        "\"PRAGMA user_version\"",
    }) |given| {
        try prefetch_expect("return .{ .one = storage.query(Row, " ++ given ++
            ", .{ctx.id}) };", .sql_built);
    }
    inline for (.{
        "ctx.id", "ctx.id.?", "ctx.now", "ctx.visitor", "ctx.user", "20", "shown", "ctx.data.q",
    }) |given| {
        try prefetch_expect("return .{ .one = storage.query(Row, text, .{" ++ given ++
            "}) };", null);
    }
    inline for (.{
        "ctx.now - 5",
        "ctx.now_us",
        "ctx.random.id(\"a\")",
        "ctx.data",
        "ctx.data.q.len",
        "\"text\"",
        "shown + 1",
        "1.5",
        "-5",
        "other",
        "data.q",
        "null",
        "true",
        "ctx.id orelse 1",
        "ctx.data.q orelse \"\"",
        "other.id",
    }) |given| {
        try prefetch_expect("return .{ .one = storage.query(Row, text, .{" ++ given ++
            "}) };", .parameter);
    }
    try prefetch_expect("return .{ .one = storage.query(Row, text, given) };", .parameter);
    // A field of the data the route takes from no place the build follows.
    try prefetch_expect("return .{ .one = storage.query(Row, text, .{ctx.data.r}) };", .route);
}

/// Where the route `body` takes `ctx.id` and `ctx.data.a` from: null for one
/// that is not followed.
fn route_expect(
    comptime body: []const u8,
    id: ?scanner.ServerParam,
    a: ?scanner.ServerParam,
) !void {
    errdefer std.debug.print("of:\n{s}\n", .{body});
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    inline for (.{ .{ "ctx.id", id }, .{ "ctx.data.a", a } }) |case| {
        const param, const expected = case;
        const prefetch = try planned(arena_state.allocator(), route_start ++ body ++ "\n}\n" ++
            "// [prefetch] .get_a\n" ++
            "pub fn prefetch(ctx: R, storage: *t.Storage) t.Queries(One) {\n" ++
            "    return .{ .one = storage.query(Row, text, .{" ++ param ++ "}) };\n}\n" ++
            file_end);
        if (expected) |wanted| {
            try testing.expectEqual(null, prefetch.two_trips);
            try testing.expectEqualDeep(wanted, prefetch.prefetch_server_queries[0][0]);
        } else {
            try testing.expectEqual(.route, prefetch.two_trips.?);
        }
    }
}

test "plan: where a route takes the id and the data from" {
    const init = "return t.Message.init(.get_a, ";
    const query = struct {
        fn of(
            absent: @FieldType(scanner.QueryValue, "absent"),
            fallback: []const u8,
        ) scanner.ServerParam {
            return .{ .query_param = .{ .name = "q", .absent = absent, .fallback = fallback } };
        }
    }.of;
    const field = struct {
        fn of(
            name: []const u8,
            absent: @FieldType(scanner.QueryValue, "absent"),
        ) scanner.ServerParam {
            return .{ .body_field = .{ .field = name, .absent = absent } };
        }
    }.of;

    try route_expect(
        init ++ "params.get(\"id\"), Data{ .a = params.get(\"part\") });",
        .path_id,
        .{ .path_param = "part" },
    );
    try route_expect("const q = params.get(\"q\") orelse return null;\n" ++ init ++
        "null, Data{ .a = q });", .no_id, query(.null_value, ""));
    try route_expect(init ++ "null, .{ .a = params.get(\"q\") orelse \"x\" });", .no_id, query(
        .fallback,
        "x",
    ));
    try route_expect("const q = params.get(\"q\") orelse \"\";\n" ++ init ++
        "null, Data{ .a = if (q.len > 0) q else \"x\" });", .no_id, query(.fallback_or_empty, "x"));
    const letter = "null, .{ .a = params.get(\"q\") orelse \"\\xc3\\xa9\" });";
    try route_expect(init ++ letter, .no_id, query(.fallback, "é"));
    // Text another than the one the server would take.
    inline for (.{
        "params.get(\"q\") != null",               "q.len > 0",
        "if (params.get(\"q\")) |q| q else \"x\"", "trimmed(params.get(\"q\"))",
        "params.get(\"q\").?[1..]",                "\"x\"",
        "if (q.len > 1) q else \"x\"",             "if (q.len > 0) q else \"\\xff\"",
        "params.get(\"q\") orelse \"\\xff\"",
    }) |given| {
        try route_expect("const q = params.get(\"q\") orelse \"\";\n" ++ init ++
            "null, Data{ .a = " ++ given ++ " });", .no_id, null);
    }
    try route_expect("var q = params.get(\"q\") orelse \"\";\nq = q[1..];\n" ++ init ++
        "null, Data{ .a = q });", .no_id, null);

    const parse = "const sent = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, " ++
        ".{}) catch return null;\n";
    inline for (.{
        .{ "sent.name", field("name", .null_value) },
        .{ "sent.note", field("note", .null_value) },
        .{ "sent.note orelse \"\"", field("note", .empty) },
        .{ "sent.end", field("end", .empty) },
        .{ "sent.count", null },
        .{ "sent.other", null },
        .{ "sent.changed", null },
        .{ "sent.none", null },
        .{ "other.name", null },
    }) |case| {
        const given, const expected = case;
        // The id a body's text says may be written another way.
        const data = "Data{ .a = " ++ given ++ " });";
        try route_expect(parse ++ init ++ "sent.name, " ++ data, null, expected);
    }
    try route_expect("const a = std.json.parseFromSlice(Body, memory, body, .{}) catch " ++
        "return null;\n" ++ init ++ "null, Data{ .a = a.value.name });", .no_id, field(
        "name",
        .null_value,
    ));
    try route_expect("const Sent = struct { a: []const u8 };\n" ++
        "const sent = std.json.parseFromSliceLeaky(Sent, memory, body, .{}) catch return null;\n" ++
        init ++ "null, sent);", .no_id, field("a", .null_value));
    // Two messages, and one made elsewhere.
    try route_expect("if (late) " ++ init ++ "null, Data{});\n" ++ init ++ "params.get(\"id\"), " ++
        "Data{ .a = params.get(\"q\") });", null, null);
    try route_expect("return made(params);", null, null);
}
