//! The index of the routes (`route_table.zig`, `Index`) held to what it
//! stands for: each route of the table tried in turn, the first that
//! matches being the one. That was the server's way until 2027-01-01 and
//! lives on here.
//!
//! - Tables made when the test is compiled, held to the old code as it
//!   was: `parse.match_route`, a pattern at a time.
//! - Many more made when it runs, held to the same with the pattern read
//!   then (`match_route_read`), which the first test holds to
//!   `match_route` too.
//! - The work of a lookup, counted: a route late in a large table costs
//!   what an early one does.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const http = @import("http.zig");
const parse = @import("parse.zig");
const protocol = @import("protocol.zig");
const route_table = @import("route_table.zig");

const testing = std.testing;
const PRNG = stdx.PRNG;

const Route = struct { method: http.Method, pattern: []const u8 };

/// As the server found a route before it had an index.
fn find_in_turn(
    comptime routes: []const Route,
    method: http.Method,
    path: []const u8,
) ?route_table.Found {
    @setEvalBranchQuota(1_000_000);
    inline for (routes, 0..) |route, index| {
        if (method == route.method) {
            if (parse.match_route(path, route.pattern)) |params| {
                if (parse.route_params_id(&params)) |id| {
                    return .{ .index = index, .id = id, .params = params };
                }
            }
        }
    }
    return null;
}

/// `parse.match_route`, its pattern read when it runs.
fn match_route_read(path: []const u8, pattern: []const u8) ?parse.RouteParams {
    if (path.len == 0 or path[0] != '/') return null;
    if (pattern.len == 1) return if (path.len == 1) parse.RouteParams{} else null;
    var params = parse.RouteParams{};
    var path_segments = std.mem.splitScalar(u8, path[1..], '/');
    var pattern_segments = std.mem.splitScalar(u8, pattern[1..], '/');
    while (pattern_segments.next()) |pattern_segment| {
        const segment = path_segments.next() orelse return null;
        if (segment.len == 0) return null;
        if (pattern_segment[0] == ':') {
            params.keys[params.len] = pattern_segment[1..];
            params.values[params.len] = segment;
            params.len += 1;
        } else if (!std.mem.eql(u8, pattern_segment, segment)) return null;
    }
    return if (path_segments.next() == null) params else null;
}

fn find_read(routes: []const Route, method: http.Method, path: []const u8) ?route_table.Found {
    for (routes, 0..) |route, index| {
        if (route.method != method) continue;
        const params = match_route_read(path, route.pattern) orelse continue;
        const id = parse.route_params_id(&params) orelse continue;
        return .{ .index = index, .id = id, .params = params };
    }
    return null;
}

fn find_id_malformed_read(
    routes: []const Route,
    method: http.Method,
    path: []const u8,
) ?route_table.IdMalformed {
    for (routes, 0..) |route, index| {
        if (route.method != method) continue;
        const params = match_route_read(path, route.pattern) orelse continue;
        return .{ .index = index, .text = params.get("id").? };
    }
    return null;
}

fn expect_params(expected: *const parse.RouteParams, actual: *const parse.RouteParams) !void {
    try testing.expectEqual(expected.len, actual.len);
    // Past the last they are empty in both.
    for (expected.keys, actual.keys) |a, b| try testing.expectEqualStrings(a, b);
    for (expected.values, actual.values) |a, b| {
        try testing.expectEqualStrings(a, b);
        // The same bytes of the path, not others like them.
        if (a.len > 0) try testing.expectEqual(a.ptr, b.ptr);
    }
}

fn expect_found(expected: ?route_table.Found, actual: ?route_table.Found) !void {
    try testing.expectEqual(expected == null, actual == null);
    const want = expected orelse return;
    try testing.expectEqual(want.index, actual.?.index);
    try testing.expectEqual(want.id, actual.?.id);
    try expect_params(&want.params, &actual.?.params);
}

const id_text = "0123456789abcdef0123456789abcdef";

/// The segments of the patterns: few, so that patterns meet, some of one
/// length, some the beginning of another, an id, and one with a colon in
/// it that makes no parameter.
const segments_fixed = [_][]const u8{
    "a", "b", "ab", "ba", "aa", "abc", "new", "A", "a:b", "-", "%20", id_text,
};
const segments_parameter = [_][]const u8{ ":id", ":ref", ":name", ":x" };

/// What an address has in the place of a parameter, or of anything.
const segments_address = segments_fixed ++ [_][]const u8{
    "0123456789ABCDEF0123456789ABCDEF",
    "01234567-89ab-cdef-0123-456789abcdef",
    "0" ** 32,
    id_text ++ "0",
    "12",
    ":id",
    ":",
    "a.b",
    "\x00",
    "\xff\xfe",
    " ",
    "?",
};

const segments_most = 6;

/// A pattern the build takes: no empty segment, four parameters at most.
fn pattern_make(prng: *PRNG, buffer: []u8) []const u8 {
    // Short ones more often: they meet.
    const segments_count = @min(
        prng.int_inclusive(u32, segments_most),
        prng.int_inclusive(u32, segments_most),
    );
    if (segments_count == 0) return "/";
    var size: usize = 0;
    // Counted by their colons, as the server's compile does.
    var colons: u32 = 0;
    for (0..segments_count) |_| {
        const parameter = colons < parse.max_route_params and prng.boolean();
        const segment = if (parameter)
            segments_parameter[prng.index(segments_parameter)]
        else if (prng.boolean())
            segments_fixed[prng.index(segments_fixed)]
        else
            // The first two often, so that routes meet.
            segments_fixed[prng.int_inclusive(usize, 1)];
        if (std.mem.indexOfScalar(u8, segment, ':') != null) {
            if (colons == parse.max_route_params) break;
            colons += 1;
        }
        buffer[size] = '/';
        for (segment, buffer[size + 1 ..][0..segment.len]) |byte, *target| target.* = byte;
        size += 1 + segment.len;
    }
    return buffer[0..size];
}

/// Whether the build refuses `route` beside those before it: another of
/// its method takes all its addresses.
fn shared(routes: []const Route, route: *const Route) bool {
    for (routes) |*other| {
        if (other.method != route.method) continue;
        if (route_table.overlap(other.pattern, route.pattern) == .same) return true;
    }
    return false;
}

fn before(_: void, a: Route, b: Route) bool {
    const order = route_table.before(a.pattern, b.pattern);
    if (order != .eq) return order == .lt;
    return std.mem.order(u8, a.pattern, b.pattern) == .lt;
}

const pattern_size_max = segments_most * (1 + 40);

/// An address: a route's with something in the place of each parameter,
/// then often damaged; or one of no route.
fn address_make(prng: *PRNG, routes: []const Route, buffer: *[1024]u8) []const u8 {
    var size: usize = 0;
    if (routes.len == 0 or prng.chance(PRNG.ratio(1, 8))) {
        for (0..prng.int_inclusive(u32, segments_most + 1)) |_| {
            const segment = segments_address[prng.index(segments_address)];
            size += (std.fmt.bufPrint(buffer[size..], "/{s}", .{segment}) catch unreachable).len;
        }
    } else {
        const pattern = routes[prng.index(routes)].pattern;
        var segments = std.mem.splitScalar(u8, pattern[1..], '/');
        while (segments.next()) |segment| {
            const filled = if (segment.len > 0 and segment[0] == ':')
                if (prng.boolean()) id_text else segments_address[prng.index(segments_address)]
            else
                segment;
            size += (std.fmt.bufPrint(buffer[size..], "/{s}", .{filled}) catch unreachable).len;
        }
    }
    switch (prng.int_inclusive(u32, 11)) {
        // A slash at the end, two, one in the front, no beginning.
        0 => size += (std.fmt.bufPrint(buffer[size..], "/", .{}) catch unreachable).len,
        1 => size += (std.fmt.bufPrint(buffer[size..], "//", .{}) catch unreachable).len,
        2 => if (size > 0) return buffer[1..size],
        3 => return "",
        // Any byte, or a slash, in any place.
        4 => if (size > 0) {
            buffer[prng.int_inclusive(usize, size - 1)] = prng.int(u8);
        },
        5 => if (size > 0) {
            buffer[prng.int_inclusive(usize, size - 1)] = '/';
        },
        // Cut short, and gone on with.
        6 => size = prng.int_inclusive(usize, size),
        7 => size += (std.fmt.bufPrint(buffer[size..], "/a", .{}) catch unreachable).len,
        // More segments than any pattern has.
        8 => for (0..prng.int_inclusive(u32, 300)) |_| {
            size += (std.fmt.bufPrint(buffer[size..], "/a", .{}) catch unreachable).len;
        },
        else => {},
    }
    return buffer[0..size];
}

/// Tables made when the test is compiled. Half in the build's order; half
/// in none, which the index keeps too: the first of the table wins.
const tables_compiled = tables: {
    @setEvalBranchQuota(10_000_000);
    var tables: [8][]const Route = undefined;
    var prng = PRNG.from_seed(20270101);
    for (&tables, 0..) |*table, table_index| {
        var routes: [24]Route = undefined;
        var count: usize = 0;
        for (0..routes.len) |_| {
            var buffer: [pattern_size_max]u8 = undefined;
            const made = pattern_make(&prng, &buffer);
            const pattern = made[0..made.len].*;
            const route: Route = .{
                .method = if (prng.boolean()) .get else .post,
                .pattern = &pattern,
            };
            if (shared(routes[0..count], &route)) continue;
            routes[count] = route;
            count += 1;
        }
        if (table_index % 2 == 0) std.sort.insertion(Route, routes[0..count], {}, before);
        const kept = routes[0..count].*;
        table.* = &kept;
    }
    break :tables tables;
};

test "route table: the index finds what each route tried in turn did" {
    var prng = PRNG.from_seed_testing();
    var found_count: u32 = 0;
    inline for (tables_compiled) |routes| {
        for (0..2_000) |_| {
            var buffer: [1024]u8 = undefined;
            const path = address_make(&prng, routes, &buffer);
            errdefer std.debug.print("path '{}'\n", .{std.zig.fmtEscapes(path)});
            for (std.enums.values(http.Method)) |method| {
                const expected = find_in_turn(routes, method, path);
                try expect_found(expected, route_table.find(routes, method, path));
                // Pair: what the larger test below holds the index to.
                try expect_found(expected, find_read(routes, method, path));
                if (expected != null) {
                    found_count += 1;
                    continue;
                }
                const missed = find_id_malformed_read(routes, method, path);
                try testing.expectEqualDeep(
                    missed,
                    route_table.find_id_malformed(routes, method, path),
                );
            }
        }
    }
    try testing.expect(found_count > 1_000);
}

const Table = struct {
    const routes_max = protocol.operations_max;
    const Memory = route_table.Builder.MemoryType(routes_max, routes_max * 8);

    arena: std.heap.ArenaAllocator,
    routes: std.ArrayListUnmanaged(Route) = .empty,
    memory: *Memory,
    builder: route_table.Builder,

    fn init() !Table {
        const memory = try testing.allocator.create(Memory);
        return .{
            .arena = std.heap.ArenaAllocator.init(testing.allocator),
            .memory = memory,
            .builder = memory.builder(),
        };
    }

    fn deinit(table: *Table) void {
        testing.allocator.destroy(table.memory);
        table.arena.deinit();
    }

    fn add(table: *Table, method: http.Method, comptime format: []const u8, args: anytype) !void {
        const arena = table.arena.allocator();
        const pattern = try std.fmt.allocPrint(arena, format, args);
        try table.routes.append(arena, .{ .method = method, .pattern = pattern });
    }

    fn index(table: *Table) !route_table.Index {
        try table.builder.build(table.routes.items);
        return table.builder.index();
    }
};

test "route table: the index, over many tables, gives every route that matches" {
    var prng = PRNG.from_seed_testing();
    var several_count: u32 = 0;
    for (0..300) |table_number| {
        var table = try Table.init();
        defer table.deinit();

        const size = if (table_number % 50 == 0) 400 else prng.int_inclusive(u32, 40);
        for (0..size) |_| {
            var buffer: [pattern_size_max]u8 = undefined;
            const route: Route = .{
                .method = prng.enum_uniform(http.Method),
                .pattern = pattern_make(&prng, &buffer),
            };
            if (shared(table.routes.items, &route)) continue;
            try table.add(route.method, "{s}", .{route.pattern});
        }
        const routes = table.routes.items;
        if (prng.boolean()) std.mem.sort(Route, routes, {}, before);
        const index = try table.index();

        for (0..200) |_| {
            var buffer: [1024]u8 = undefined;
            const path = address_make(&prng, routes, &buffer);
            const method = if (routes.len > 0 and prng.boolean())
                routes[prng.index(routes)].method
            else
                prng.enum_uniform(http.Method);
            errdefer {
                std.debug.print("{s} '{}'\n", .{ @tagName(method), std.zig.fmtEscapes(path) });
                for (routes) |route| {
                    std.debug.print("  {s} {s}\n", .{ @tagName(route.method), route.pattern });
                }
            }
            const expected = find_read(routes, method, path);
            try expect_found(expected, route_table.find_in(&index, method, path));
            if (expected == null) try testing.expectEqualDeep(
                find_id_malformed_read(routes, method, path),
                route_table.find_id_malformed_in(&index, method, path),
            );

            // Each that matches, its `:id` or not, and each once.
            var given = [_]bool{false} ** Table.routes_max;
            var matches: route_table.Matches = undefined;
            matches.start(&index, method, path);
            var given_count: u32 = 0;
            while (matches.next()) |route| {
                try testing.expect(!given[route]);
                given[route] = true;
                given_count += 1;
            }
            if (given_count > 1) several_count += 1;
            for (routes, given[0..routes.len]) |route, was_given| {
                const match = route.method == method and
                    match_route_read(path, route.pattern) != null;
                try testing.expectEqual(match, was_given);
            }
        }
    }
    // Fixed text and a parameter side by side were met (some 900 times).
    errdefer std.debug.print("{d} addresses had several\n", .{several_count});
    try testing.expect(several_count > 300);
}

test "route table: fixed text and a parameter side by side at every level there may be" {
    const segments_max = protocol.route_pattern_max / 2;
    var routes: [segments_max]Route = undefined;
    const text = "/a" ** segments_max;
    var patterns: [segments_max][text.len]u8 = undefined;
    for (&routes, &patterns, 1..) |*route, *pattern, count| {
        // `/:x`, `/a/:x`, `/a/a/:x`: the last is fixed text whole.
        const head = text[0 .. 2 * (count - 1)];
        const tail = if (count == segments_max) "/a" else "/:x";
        const made = std.fmt.bufPrint(pattern, "{s}{s}", .{ head, tail }) catch unreachable;
        route.* = .{ .method = .get, .pattern = made };
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const index = try route_table.Index.init(arena.allocator(), &routes);
    for (1..segments_max + 2) |count| {
        const path = ("/a" ** (segments_max + 1))[0 .. 2 * count];
        try expect_found(
            find_read(&routes, .get, path),
            route_table.find_in(&index, .get, path),
        );
    }
    try testing.expect(route_table.find_in(&index, .get, text) != null);
}

test "route table: two routes that take the same addresses have no index" {
    for ([_][2][]const u8{
        .{ "/", "/" },
        .{ "/orders", "/orders" },
        .{ "/orders/:id", "/orders/:ref" },
        .{ "/orders/:id/lines", "/orders/:ref/lines" },
    }) |patterns| {
        var table = try Table.init();
        defer table.deinit();

        try table.add(.get, "{s}", .{patterns[0]});
        // By another method, it is no other's.
        try table.add(.post, "{s}", .{patterns[1]});
        _ = try table.index();
        try table.add(.get, "{s}", .{patterns[1]});
        try testing.expectError(error.RoutesShared, table.index());
        try testing.expectEqual([2]u16{ 0, 2 }, table.builder.shared);
    }
}

/// How many segments of the table an address was held against.
fn work(index: *const route_table.Index, method: http.Method, path: []const u8) !u32 {
    var matches: route_table.Matches = undefined;
    matches.start(index, method, path);
    var found = false;
    while (matches.next()) |_| found = true;
    try testing.expect(found);
    return matches.compared;
}

test "route table: a late route of a large table costs what an early one does" {
    const Shape = enum { flat, groups, under_a_prefix, under_a_parameter };
    for (std.enums.values(Shape)) |shape| {
        var table = try Table.init();
        defer table.deinit();

        const count = protocol.operations_max;
        for (0..count) |number| switch (shape) {
            .flat => try table.add(.get, "/page_{d:0>4}", .{number}),
            .groups => switch (number % 5) {
                0 => try table.add(.get, "/things_{d:0>4}", .{number / 5}),
                1 => try table.add(.get, "/things_{d:0>4}/new", .{number / 5}),
                2 => try table.add(.get, "/things_{d:0>4}/{s}", .{ number / 5, ":id" }),
                3 => try table.add(.get, "/things_{d:0>4}/{s}/lines", .{ number / 5, ":id" }),
                4 => try table.add(.get, "/things_{d:0>4}/{s}/notes", .{ number / 5, ":id" }),
                else => unreachable,
            },
            .under_a_prefix => try table.add(.get, "/api/v1/page_{d:0>4}", .{number}),
            .under_a_parameter => try table.add(.get, "/{s}/page_{d:0>4}", .{ ":shop", number }),
        };
        std.mem.sort(Route, table.routes.items, {}, before);
        const index = try table.index();

        // Halving 1,000 takes at most ten steps, and no other level of
        // these tables has more than two siblings of fixed text.
        const work_max = std.math.log2_int_ceil(u32, count) + 2 * 2;
        comptime assert(std.math.log2_int_ceil(u32, count) == 10);
        for (table.routes.items) |route| {
            // The pattern is an address of its own: `:id` in the
            // parameter's place.
            const compared = try work(&index, .get, route.pattern);
            errdefer std.debug.print("{s}: {d} compared\n", .{ route.pattern, compared });
            try testing.expect(compared > 0);
            try testing.expect(compared <= work_max);
        }
        // No route's: no dearer. Nor is one of many segments, or none.
        for ([_][]const u8{ "/page_9999", "/api/v1/page_9999", "/x/y/z", "/" ** 5_000 }) |path| {
            var matches: route_table.Matches = undefined;
            matches.start(&index, .get, path);
            try testing.expectEqual(null, matches.next());
            try testing.expect(matches.compared <= work_max);
        }
    }
}
