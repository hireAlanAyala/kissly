//! Which route of a project's table a request is for. One rule, for the
//! server, for the simulated server of `kissly check`, for the build
//! and for every SDK (owner, 2026-12-26, `docs/plans/syntax-audit.md`,
//! "2. Route"):
//!
//! - The address decides, never a `route`: a request is for one action or
//!   for none. A `route` that gives none has refused the request; it is
//!   not offered to another.
//! - A route matches by its method, its pattern's segments
//!   (`parse.match_route`), and its `:id`, which is an id or the route
//!   does not match (`parse.route_params_id`).
//! - Where two match, fixed text wins over a parameter: `/products/new`
//!   over `/products/:name`. One wins when it has fixed text wherever they
//!   differ. Two of which neither wins (`/a/:x/c` and `/a/b/:y`, at
//!   `/a/b/c`) are refused by the build (`overlap`).
//!
//! The build writes the table with the winner first (`before`), so the
//! first route that matches is the one. It is found by an index of the
//! patterns' segments (`Index`), not by trying each. `packages/vectors/
//! route_table_vectors.json` holds a table and requests, written by the
//! test below; each SDK answers them as the server does.

const std = @import("std");
const assert = std.debug.assert;
const http = @import("http.zig");
const parse = @import("parse.zig");
const protocol = @import("protocol.zig");

pub const Found = struct {
    /// The route's place in the table.
    index: usize,
    /// The path's `:id`, or zero when the pattern has none.
    id: u128,
    /// Slices of the request's path.
    params: parse.RouteParams,
};

/// The route of `routes` a request is for, or null. `path` has no query
/// string: the caller cut it. Inline, so that a caller is not given a
/// copy for each table: what runs is `find_in`, one for them all.
pub inline fn find(comptime routes: anytype, method: http.Method, path: []const u8) ?Found {
    return find_in(comptime index_of(routes), method, path);
}

/// `find`, by a table's index.
pub fn find_in(index: *const Index, method: http.Method, path: []const u8) ?Found {
    var matches: Matches = undefined;
    matches.start(index, method, path);
    var found: ?Found = null;
    while (matches.next()) |route| {
        // The first of the table wins, whatever the order they come in.
        if (found) |best| if (best.index < route) continue;
        const params = matches.params(route);
        const id = parse.route_params_id(&params) orelse continue;
        found = .{ .index = route, .id = id, .params = params };
    }
    return found;
}

/// A route that a request misses by its `:id` alone.
pub const IdMalformed = struct {
    /// The route's place in the table.
    index: usize,
    /// What stands in the id's place: a slice of the request's path.
    text: []const u8,
};

/// Of a request that is for no route (`find` gave none): the first route
/// whose method and pattern it has, with something in the place of the
/// `:id` that is no id. Null when there is none. Asked only to say why,
/// so it is no part of a request's path.
pub fn find_id_malformed(
    comptime routes: anytype,
    method: http.Method,
    path: []const u8,
) ?IdMalformed {
    return find_id_malformed_in(comptime index_of(routes), method, path);
}

/// `find_id_malformed`, by a table's index.
pub fn find_id_malformed_in(
    index: *const Index,
    method: http.Method,
    path: []const u8,
) ?IdMalformed {
    var matches: Matches = undefined;
    matches.start(index, method, path);
    var missed: ?IdMalformed = null;
    while (matches.next()) |route| {
        const params = matches.params(route);
        // Pair: with an id, or a pattern that has none, `find` had this
        // route.
        assert(parse.route_params_id(&params) == null);
        if (missed) |best| if (best.index < route) continue;
        missed = .{ .index = route, .text = params.get("id").? };
    }
    return missed;
}

// =====================================================================
// The index
//
// A table's patterns as a tree of their segments, so that what a request
// costs does not grow with its route's place in the table, nor much with
// the table (1,000 actions: 2027-01-01, the last route was served a third
// slower than one in the middle, each route being tried in turn).
//
// Plain data, made from the table once: when the server starts
// (`Index.init`, `tables_prepared.zig`), or by the compiler for a program
// compiled with its table (`index_of`, an SDK's). Nothing in it depends on
// a request. There is no hash, and so none a visitor can aim at: a segment
// is found among its siblings by halving.
// =====================================================================

/// One place in the tree: the segments that lead to it, from its
/// method's root, are those a route's pattern begins with.
pub const Node = struct {
    /// The fixed text that leads here; empty for a parameter's node and
    /// for a method's root.
    text: []const u8,
    /// Where its children are in `Index.nodes`, all together: those of
    /// fixed text in `segment_order`, then the one of every parameter.
    children: u32,
    fixed_count: u32,
    parameter: bool,
    /// The route whose pattern ends here, by its place in the table.
    route: ?u16,
};

/// The parameters of a route's pattern.
pub const Parameters = struct {
    count: u8,
    /// Their names, without the colon.
    names: [parse.max_route_params][]const u8,
    /// Which segments of the pattern they are, the first being zero.
    segments: [parse.max_route_params]u8,
};

pub const Index = struct {
    /// The root of each method first, by its value.
    nodes: []const Node,
    /// By a route's place in the table.
    parameters: []const Parameters,

    /// The index of a table that is read when the program runs. It is in
    /// memory of `gpa`, which is never given back: an index is made once, at
    /// the start, and lives as long as its table.
    pub fn init(
        gpa: std.mem.Allocator,
        routes: anytype,
    ) error{ OutOfMemory, RoutesShared }!Index {
        assert(routes.len <= protocol.operations_max);
        // What only the making needs.
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();

        const nodes_max = nodes_count_max(routes);
        const scratch = arena.allocator();
        var builder: Builder = .{
            .nodes = try scratch.alloc(Node, nodes_max),
            .ranges = try scratch.alloc(Builder.Range, nodes_max),
            .parameters = try scratch.alloc(Parameters, routes.len),
            .order = try scratch.alloc(u16, routes.len),
            .rests = try scratch.alloc([]const u8, routes.len),
            .steps = try scratch.alloc(Step, routes.len),
        };
        try builder.build(routes);
        const made = builder.index();
        const nodes = try gpa.dupe(Node, made.nodes);
        errdefer gpa.free(nodes);
        return .{ .nodes = nodes, .parameters = try gpa.dupe(Parameters, made.parameters) };
    }
};

/// The most nodes the index of `routes` has: a root for each method, and a
/// node for each segment of each pattern.
fn nodes_count_max(routes: anytype) usize {
    var segments_count: usize = 0;
    for (routes) |route| segments_count += std.mem.count(u8, route.pattern, "/");
    return methods_count + segments_count;
}

pub const methods_count = std.enums.values(http.Method).len;

/// The most segments of a pattern: each is a slash and a byte or more. An
/// address of more is no route's, and is not read to its end.
const segments_max = protocol.route_pattern_max / 2;

comptime {
    for (std.enums.values(http.Method), 0..) |method, at| assert(@intFromEnum(method) == at);
    assert(segments_max <= std.math.maxInt(u8));
    assert(protocol.operations_max <= std.math.maxInt(u16));
}

/// The order of fixed segments among siblings: the shorter first, so that
/// most are told apart without their bytes being read.
fn segment_order(a: []const u8, b: []const u8) std.math.Order {
    if (a.len != b.len) return std.math.order(a.len, b.len);
    return std.mem.order(u8, a, b);
}

/// The routes whose method and pattern a request has, one at a time and
/// in no order that means anything: of more than one, the caller takes
/// the first of the table. An `:id` is not read here (`params`).
///
/// Bounded by the table: a walk goes to each node at most once, and a
/// pattern has at most `parse.max_route_params` parameters. An address is
/// only ever in two places at a level where the table has fixed text and
/// a parameter side by side.
pub const Matches = struct {
    index: *const Index,
    /// The address's segments. None for "/", whose route is the root's.
    segments: [segments_max][]const u8,
    segments_count: u32,
    /// The nodes still to go to, each deeper than the one before it, so
    /// there are never more than there are levels.
    waiting: [segments_max + 1]Waiting,
    waiting_count: u32,
    /// How many segments were held against the address's so far: the
    /// work a request costs, counted for the test that bounds it.
    compared: u32,

    const Waiting = struct { node: u32, depth: u32 };

    pub fn start(
        matches: *Matches,
        index: *const Index,
        method: http.Method,
        path: []const u8,
    ) void {
        assert(index.nodes.len >= methods_count);
        matches.index = index;
        matches.segments_count = 0;
        matches.waiting_count = 0;
        matches.compared = 0;
        if (!matches.segments_read(path)) return;
        matches.waiting[0] = .{ .node = @intFromEnum(method), .depth = 0 };
        matches.waiting_count = 1;
    }

    /// Cut the address into its segments. False when no pattern has them:
    /// it is no path, one is empty ("//", a slash at the end), or there
    /// are more than a pattern may have.
    fn segments_read(matches: *Matches, path: []const u8) bool {
        if (path.len == 0 or path[0] != '/') return false;
        if (path.len == 1) return true;
        var start_at: usize = 1;
        for (&matches.segments) |*segment| {
            const slash = std.mem.indexOfScalarPos(u8, path, start_at, '/');
            segment.* = path[start_at .. slash orelse path.len];
            if (segment.len == 0) return false;
            matches.segments_count += 1;
            start_at = (slash orelse return true) + 1;
        }
        return false;
    }

    /// The place in the table of the next that matches, or null.
    pub fn next(matches: *Matches) ?u16 {
        for (0..matches.index.nodes.len + 1) |_| {
            if (matches.waiting_count == 0) return null;
            matches.waiting_count -= 1;
            if (matches.descend(matches.waiting[matches.waiting_count])) |route| return route;
        } else unreachable;
    }

    /// From a node to the one where the address ends, by its fixed text
    /// where there is some. A parameter beside it waits.
    fn descend(matches: *Matches, from: Matches.Waiting) ?u16 {
        const nodes = matches.index.nodes;
        var node = &nodes[from.node];
        const segments = matches.segments[from.depth..matches.segments_count];
        for (segments, from.depth + 1..) |segment, depth| {
            const fixed = matches.child_fixed(node, segment);
            if (node.parameter) {
                const parameter = node.children + node.fixed_count;
                if (fixed == null) {
                    node = &nodes[parameter];
                    continue;
                }
                matches.waiting[matches.waiting_count] = .{
                    .node = parameter,
                    .depth = @intCast(depth),
                };
                matches.waiting_count += 1;
            }
            node = &nodes[fixed orelse return null];
        }
        return node.route;
    }

    /// The child of `node` whose fixed text is `segment`, by halving.
    fn child_fixed(matches: *Matches, node: *const Node, segment: []const u8) ?u32 {
        assert(segment.len > 0);
        var low: u32 = node.children;
        var high: u32 = node.children + node.fixed_count;
        while (low < high) {
            const middle = low + (high - low) / 2;
            matches.compared += 1;
            switch (segment_order(segment, matches.index.nodes[middle].text)) {
                .eq => return middle,
                .lt => high = middle,
                .gt => low = middle + 1,
            }
        }
        return null;
    }

    /// The parameters of `route`, which `next` gave, as the address has
    /// them.
    pub fn params(matches: *const Matches, route: u16) parse.RouteParams {
        const parameters = &matches.index.parameters[route];
        var result: parse.RouteParams = .{ .len = parameters.count };
        for (
            result.keys[0..parameters.count],
            result.values[0..parameters.count],
            parameters.names[0..parameters.count],
            parameters.segments[0..parameters.count],
        ) |*key, *value, name, segment| {
            assert(segment < matches.segments_count);
            key.* = name;
            value.* = matches.segments[segment];
        }
        return result;
    }
};

/// The index of `routes`: one for a table, however many places ask.
pub fn index_of(comptime routes: anytype) *const Index {
    return &IndexOfType(routes).index;
}

fn IndexOfType(comptime routes: anytype) type {
    return struct {
        const index: Index = made: {
            // Each route is ordered among the others once a level, in some
            // ten steps of a few bytes each, and its bytes are read a few
            // times over. The compiler keeps the allowance in 32 bits.
            const allowance = 256 * protocol.route_pattern_max;
            assert(routes.len <= protocol.operations_max);
            assert((protocol.operations_max + 1) * allowance <= std.math.maxInt(u32));
            @setEvalBranchQuota((routes.len + 1) * allowance);

            var memory: Builder.MemoryType(routes.len, nodes_count_max(routes)) = undefined;
            var builder = memory.builder();
            builder.build(routes) catch |err| switch (err) {
                // The build said so first, at the developer's line.
                error.RoutesShared => @compileError("two routes take the same addresses: " ++
                    routes[builder.shared[0]].pattern ++ " and " ++
                    routes[builder.shared[1]].pattern),
            };
            const nodes = builder.nodes[0..builder.nodes_count].*;
            const parameters = builder.parameters[0..routes.len].*;
            break :made .{ .nodes = &nodes, .parameters = &parameters };
        };
    };
}

/// Makes an index, in memory it is given: a list with a place for each
/// route, or for each node (`nodes_count_max`).
pub const Builder = struct {
    nodes: []Node,
    nodes_count: u32 = 0,
    parameters: []Parameters,
    /// The routes, those of a node together.
    order: []u16,
    /// Each node's in `order`, and how many segments lead to it.
    ranges: []Range,
    /// Where each route's pattern goes on after the segments that lead
    /// to its node: at a slash, or the pattern's end.
    rests: [][]const u8,
    /// Those of the node whose children are being added.
    steps: []Step,
    /// Two that take the same addresses.
    shared: [2]u16 = undefined,

    const Range = struct { start: u16, end: u16, depth: u8 };

    /// A builder's memory where its size is known to the compiler.
    pub fn MemoryType(comptime routes_max: usize, comptime nodes_max: usize) type {
        return struct {
            nodes: [nodes_max]Node,
            parameters: [routes_max]Parameters,
            order: [routes_max]u16,
            ranges: [nodes_max]Range,
            rests: [routes_max][]const u8,
            steps: [routes_max]Step,

            pub fn builder(memory: *@This()) Builder {
                return .{
                    .nodes = &memory.nodes,
                    .parameters = &memory.parameters,
                    .order = &memory.order,
                    .ranges = &memory.ranges,
                    .rests = &memory.rests,
                    .steps = &memory.steps,
                };
            }
        };
    }

    pub fn build(builder: *Builder, routes: anytype) error{RoutesShared}!void {
        assert(routes.len <= builder.parameters.len);
        builder.nodes_count = 0;
        var ordered: u16 = 0;
        for (std.enums.values(http.Method)) |method| {
            const start = ordered;
            for (routes, 0..) |route, at| {
                if (route.method != method) continue;
                builder.order[ordered] = @intCast(at);
                ordered += 1;
            }
            builder.node_add("", .{ .start = start, .end = ordered, .depth = 0 });
        }
        assert(ordered == routes.len);
        for (routes, 0..) |route, at| {
            assert(route.pattern.len <= protocol.route_pattern_max);
            assert(route.pattern[0] == '/');
            builder.parameters[at] = .{
                .count = 0,
                .names = .{&.{}} ** parse.max_route_params,
                .segments = .{0} ** parse.max_route_params,
            };
            builder.rests[at] = if (route.pattern.len == 1) "" else route.pattern;
        }
        // Level by level: a node's children are added together.
        var node: u32 = 0;
        while (node < builder.nodes_count) : (node += 1) try builder.children_add(node);
    }

    /// The index, for as long as the builder lives and builds no other.
    pub fn index(builder: *const Builder) Index {
        return .{
            .nodes = builder.nodes[0..builder.nodes_count],
            .parameters = builder.parameters,
        };
    }

    fn node_add(builder: *Builder, text: []const u8, range: Range) void {
        builder.nodes[builder.nodes_count] = .{
            .text = text,
            .children = 0,
            .fixed_count = 0,
            .parameter = false,
            .route = null,
        };
        builder.ranges[builder.nodes_count] = range;
        builder.nodes_count += 1;
    }

    /// A node's children, from the routes whose patterns go through it.
    fn children_add(builder: *Builder, at: u32) error{RoutesShared}!void {
        const range = builder.ranges[at];
        const node = &builder.nodes[at];
        node.children = builder.nodes_count;
        const routes = builder.order[range.start..range.end];
        const steps = builder.steps[0..routes.len];
        for (steps, routes) |*step, route| {
            const rest = builder.rests[route];
            const segment = if (rest.len == 0) "" else segment_first(rest);
            step.* = .{ .route = route, .segment = segment };
        }
        std.mem.sort(Step, steps, {}, Step.before);

        for (steps, 0..) |step, step_at| {
            const place: u16 = range.start + @as(u16, @intCast(step_at));
            builder.order[place] = step.route;
            const first = step_at == 0 or Step.order(&steps[step_at - 1], &step) != .eq;
            if (step.segment.len == 0) {
                if (!first) {
                    builder.shared = .{ steps[step_at - 1].route, step.route };
                    return error.RoutesShared;
                }
                node.route = step.route;
                continue;
            }
            const parameter = is_param(step.segment);
            if (first) {
                // The parameters' child is the last, and the only one.
                assert(!node.parameter);
                if (parameter) node.parameter = true else node.fixed_count += 1;
                builder.node_add(
                    if (parameter) "" else step.segment,
                    .{ .start = place, .end = place, .depth = range.depth + 1 },
                );
            }
            builder.ranges[builder.nodes_count - 1].end += 1;
            if (parameter) {
                const parameters = &builder.parameters[step.route];
                assert(parameters.count < parse.max_route_params);
                parameters.names[parameters.count] = step.segment[1..];
                parameters.segments[parameters.count] = range.depth;
                parameters.count += 1;
            }
            builder.rests[step.route] = builder.rests[step.route][1 + step.segment.len ..];
        }
    }
};

/// A route at a node of the tree, and the segment its pattern goes on by.
const Step = struct {
    /// Empty when the pattern ends at the node.
    segment: []const u8,
    route: u16,

    /// The one that ends here, then those of fixed text, then the
    /// parameters': they are one child, whatever their names.
    fn order(a: *const Step, b: *const Step) std.math.Order {
        if (a.segment.len == 0 or b.segment.len == 0) {
            return std.math.order(@min(1, a.segment.len), @min(1, b.segment.len));
        }
        const a_parameter = is_param(a.segment);
        const b_parameter = is_param(b.segment);
        if (a_parameter != b_parameter) return if (b_parameter) .lt else .gt;
        return if (a_parameter) .eq else segment_order(a.segment, b.segment);
    }

    /// The table's order decides what is equal, for one index everywhere.
    fn before(_: void, a: Step, b: Step) bool {
        return switch (order(&a, &b)) {
            .lt => true,
            .gt => false,
            .eq => a.route < b.route,
        };
    }
};

/// The first segment of the rest of a pattern, which begins at its slash.
fn segment_first(rest: []const u8) []const u8 {
    assert(rest[0] == '/');
    const end = std.mem.indexOfScalarPos(u8, rest, 1, '/') orelse rest.len;
    // The build refuses an empty one.
    assert(end > 1);
    return rest[1..end];
}

/// The order of the table: of two patterns that match one address, the
/// one with more fixed text, which is the one that wins, comes before.
/// Patterns that never do are in an order too, so that the table is the
/// same on every machine; the caller settles what is equal.
pub fn before(a: []const u8, b: []const u8) std.math.Order {
    return std.math.order(exactness(b), exactness(a));
}

/// The segments of a pattern, those of fixed text counted twice.
fn exactness(pattern: []const u8) u32 {
    assert(pattern[0] == '/');
    var score: u32 = 0;
    var segments = std.mem.tokenizeScalar(u8, pattern, '/');
    while (segments.next()) |segment| {
        score += if (is_param(segment)) 1 else 2;
    }
    return score;
}

/// How two patterns of one method stand to each other.
pub const Overlap = enum {
    /// No address matches both.
    apart,
    /// Every address of one is the other's.
    same,
    /// An address matches both, and the first, or the second, wins.
    first,
    second,
    /// An address matches both, and neither wins.
    neither,
};

pub fn overlap(a: []const u8, b: []const u8) Overlap {
    assert(a[0] == '/');
    assert(b[0] == '/');
    var a_segments = std.mem.splitScalar(u8, a, '/');
    var b_segments = std.mem.splitScalar(u8, b, '/');
    var a_wins = false;
    var b_wins = false;
    while (a_segments.next()) |a_segment| {
        const b_segment = b_segments.next() orelse return .apart;
        const a_param = is_param(a_segment);
        const b_param = is_param(b_segment);
        if (a_param and b_param) continue;
        if (!a_param and !b_param) {
            if (!std.mem.eql(u8, a_segment, b_segment)) return .apart;
        } else if (a_param) {
            if (!param_takes(a_segment, b_segment)) return .apart;
            b_wins = true;
        } else {
            if (!param_takes(b_segment, a_segment)) return .apart;
            a_wins = true;
        }
    }
    if (b_segments.next() != null) return .apart;
    if (a_wins and b_wins) return .neither;
    if (a_wins) return .first;
    return if (b_wins) .second else .same;
}

/// Whether the parameter `param` of a pattern matches the fixed text
/// `text` of another: never when it is empty, and an `:id` only when the
/// text is an id.
fn param_takes(param: []const u8, text: []const u8) bool {
    assert(is_param(param));
    assert(!is_param(text));
    if (text.len == 0) return false;
    return !std.mem.eql(u8, param, ":id") or parse.id_parse(text) != null;
}

/// An address both patterns match, for a person to read: the fixed text
/// of either, and the first's parameter by its name where neither has
/// any.
pub fn address_shared(writer: anytype, a: []const u8, b: []const u8) !void {
    assert(overlap(a, b) != .apart);
    var a_segments = std.mem.splitScalar(u8, a[1..], '/');
    var b_segments = std.mem.splitScalar(u8, b[1..], '/');
    while (a_segments.next()) |a_segment| {
        const b_segment = b_segments.next().?;
        const segment = if (is_param(a_segment)) b_segment else a_segment;
        try writer.print("/{s}", .{segment});
    }
}

fn is_param(segment: []const u8) bool {
    return segment.len > 0 and segment[0] == ':';
}

// =====================================================================
// Tests
// =====================================================================

test "route table: how two patterns stand to each other" {
    const id = "0123456789abcdef0123456789abcdef";
    const cases = [_]struct { a: []const u8, b: []const u8, is: Overlap }{
        .{ .a = "/", .b = "/", .is = .same },
        .{ .a = "/", .b = "/:page", .is = .apart },
        .{ .a = "/orders", .b = "/orders", .is = .same },
        .{ .a = "/orders", .b = "/orders/:id", .is = .apart },
        .{ .a = "/orders/:id", .b = "/orders/:ref", .is = .same },
        .{ .a = "/pages/about", .b = "/pages/:name", .is = .first },
        .{ .a = "/pages/:name", .b = "/pages/about", .is = .second },
        .{ .a = "/a/:x/:y", .b = "/a/b/c", .is = .second },
        .{ .a = "/a/b/:y", .b = "/a/:x/:y", .is = .first },
        .{ .a = "/a/:x/c", .b = "/a/b/:y", .is = .neither },
        .{ .a = "/a/:x/c", .b = "/a/b/d", .is = .apart },
        .{ .a = "/:shop/orders", .b = "/pages/:name", .is = .neither },
        // An `:id` takes an id, and `new` is none.
        .{ .a = "/orders/new", .b = "/orders/:id", .is = .apart },
        .{ .a = "/orders/:id/lines", .b = "/orders/new/:part", .is = .apart },
        .{ .a = "/orders/" ++ id, .b = "/orders/:id", .is = .first },
        .{ .a = "/orders/:id/lines", .b = "/orders/" ++ id ++ "/:part", .is = .neither },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case.a, case.b });
        try std.testing.expectEqual(case.is, overlap(case.a, case.b));
        const turned: Overlap = switch (case.is) {
            .first => .second,
            .second => .first,
            .apart, .same, .neither => case.is,
        };
        try std.testing.expectEqual(turned, overlap(case.b, case.a));
        // The table's order puts the winner first.
        if (case.is == .first) try std.testing.expectEqual(.lt, before(case.a, case.b));
        if (case.is == .second) try std.testing.expectEqual(.gt, before(case.a, case.b));
    }
    var address_buf: [64]u8 = undefined;
    var address = std.io.fixedBufferStream(&address_buf);
    try address_shared(address.writer(), "/a/:x/c/:d", "/a/b/:y/:e");
    try std.testing.expectEqualStrings("/a/b/c/:e", address.getWritten());
}

const TestRoute = struct { action: []const u8, method: http.Method, pattern: []const u8 };

/// A table as the build writes it, the winner of any two first: the
/// scanner's test holds its own order to this one.
pub const vector_routes = [_]TestRoute{
    .{ .action = "draft_lines", .method = .get, .pattern = "/orders/draft/lines" },
    .{ .action = "order_lines", .method = .get, .pattern = "/orders/:id/lines" },
    .{ .action = "about", .method = .get, .pattern = "/pages/about" },
    .{ .action = "order_part", .method = .get, .pattern = "/orders/:ref/:part" },
    .{ .action = "change_page", .method = .post, .pattern = "/pages/:name" },
    .{ .action = "get_page", .method = .get, .pattern = "/pages/:name" },
    .{ .action = "home", .method = .get, .pattern = "/" },
};

const vector_id = "0123456789abcdef0123456789abcdef";
const vector_dashed = "01234567-89ab-cdef-0123-456789abcdef";
const vector_upper = "0123456789ABCDEF0123456789ABCDEF";
const vector_zeros = "0" ** 32;

const vector_requests = [_]struct { method: http.Method, target: []const u8, action: ?[]const u8 }{
    .{ .method = .get, .target = "/", .action = "home" },
    .{ .method = .get, .target = "/?page=2", .action = "home" },
    // Fixed text, and a parameter beside it.
    .{ .method = .get, .target = "/pages/about", .action = "about" },
    .{ .method = .get, .target = "/pages/about?from=mail", .action = "about" },
    .{ .method = .get, .target = "/pages/abouts", .action = "get_page" },
    .{ .method = .get, .target = "/pages/About", .action = "get_page" },
    // By its method: the fixed text is a GET's.
    .{ .method = .post, .target = "/pages/about", .action = "change_page" },
    .{ .method = .put, .target = "/pages/about", .action = null },
    // Fixed text in two places, in one, in none.
    .{ .method = .get, .target = "/orders/draft/lines", .action = "draft_lines" },
    .{ .method = .get, .target = "/orders/" ++ vector_id ++ "/lines", .action = "order_lines" },
    .{ .method = .get, .target = "/orders/" ++ vector_dashed ++ "/lines", .action = "order_lines" },
    .{ .method = .get, .target = "/orders/" ++ vector_id ++ "/notes", .action = "order_part" },
    .{ .method = .get, .target = "/orders/draft/notes", .action = "order_part" },
    // An `:id` that is no id: not its route, though the text fits.
    .{ .method = .get, .target = "/orders/12/lines", .action = "order_part" },
    .{ .method = .get, .target = "/orders/" ++ vector_upper ++ "/lines", .action = "order_part" },
    .{ .method = .get, .target = "/orders/" ++ vector_zeros ++ "/lines", .action = "order_part" },
    // None.
    .{ .method = .get, .target = "/pages", .action = null },
    .{ .method = .get, .target = "/pages/", .action = null },
    .{ .method = .get, .target = "/pages/about/", .action = null },
    .{ .method = .get, .target = "/orders/draft", .action = null },
};

test "route table: a request is for one route, the vectors" {
    for (vector_requests) |request| {
        errdefer std.debug.print("{s} {s}\n", .{ @tagName(request.method), request.target });
        const end = std.mem.indexOfScalar(u8, request.target, '?') orelse request.target.len;
        const found = find(vector_routes, request.method, request.target[0..end]);
        try std.testing.expectEqual(request.action == null, found == null);
        const action = request.action orelse continue;
        try std.testing.expectEqualStrings(action, vector_routes[found.?.index].action);
    }

    var out = std.ArrayList(u8).init(std.testing.allocator);
    defer out.deinit();

    const w = out.writer();
    try w.writeAll("{\n  \"_comment\": \"Which route a request is for. Written by " ++
        "src/dte/route_table.zig; the routes are in the order the build writes " ++
        "them.\",\n  \"routes\": [\n");
    for (vector_routes, 1..) |route, count| {
        try w.print("    {{\"action\": \"{s}\", ", .{route.action});
        try w.print("\"method\": \"{s}\", ", .{@tagName(route.method)});
        try w.print("\"pattern\": \"{s}\"}}", .{route.pattern});
        try w.writeAll(if (count == vector_routes.len) "\n" else ",\n");
    }
    try w.writeAll("  ],\n  \"requests\": [\n");
    for (vector_requests, 1..) |request, count| {
        try w.print("    {{\"method\": \"{s}\", \"target\": \"{s}\", \"action\": ", .{
            @tagName(request.method), request.target,
        });
        if (request.action) |action| try w.print("\"{s}\"", .{action}) else try w.writeAll("null");
        try w.writeAll(if (count == vector_requests.len) "}\n" else "},\n");
    }
    try w.writeAll("  ]\n}\n");
    try @import("vectors.zig").check(
        "packages/vectors/route_table_vectors.json",
        .text,
        out.items,
    );
}

test "route table: a request that misses its route by the id alone" {
    const routes = [_]TestRoute{
        .{ .action = "get_order", .method = .get, .pattern = "/orders/:id" },
        .{ .action = "drop_order", .method = .delete, .pattern = "/orders/:id" },
        .{ .action = "order_part", .method = .get, .pattern = "/orders/:id/:part" },
        .{ .action = "get_page", .method = .post, .pattern = "/pages/:name" },
    };
    const cases = [_]struct {
        method: http.Method,
        path: []const u8,
        action: ?[]const u8,
        text: []const u8 = "",
    }{
        .{ .method = .get, .path = "/orders/abc", .action = "get_order", .text = "abc" },
        .{ .method = .delete, .path = "/orders/abc", .action = "drop_order", .text = "abc" },
        .{ .method = .get, .path = "/orders/7/lines", .action = "order_part", .text = "7" },
        .{
            .method = .get,
            .path = "/orders/" ++ vector_upper,
            .action = "get_order",
            .text = vector_upper,
        },
        .{
            .method = .get,
            .path = "/orders/" ++ vector_zeros,
            .action = "get_order",
            .text = vector_zeros,
        },
        // Another method, another number of parts, nothing in the id's
        // place, no route at all: the id is not what is wrong.
        .{ .method = .put, .path = "/orders/abc", .action = null },
        .{ .method = .get, .path = "/orders/abc/lines/1", .action = null },
        .{ .method = .get, .path = "/orders/", .action = null },
        .{ .method = .get, .path = "/order/abc", .action = null },
        .{ .method = .get, .path = "/pages/abc", .action = null },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ @tagName(case.method), case.path });
        try std.testing.expectEqual(null, find(routes, case.method, case.path));
        const missed = find_id_malformed(routes, case.method, case.path);
        try std.testing.expectEqual(case.action == null, missed == null);
        const action = case.action orelse continue;
        try std.testing.expectEqualStrings(action, routes[missed.?.index].action);
        try std.testing.expectEqualStrings(case.text, missed.?.text);
    }
}
