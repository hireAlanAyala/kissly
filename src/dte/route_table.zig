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
//! first route that matches is the one. `packages/vectors/
//! route_table_vectors.json` holds a table and requests, written by the
//! test below; each SDK answers them as the server does.

const std = @import("std");
const assert = std.debug.assert;
const http = @import("http.zig");
const parse = @import("parse.zig");

pub const Found = struct {
    /// The route's place in the table.
    index: usize,
    /// The path's `:id`, or zero when the pattern has none.
    id: u128,
    /// Slices of the request's path.
    params: parse.RouteParams,
};

/// The route of `routes` a request is for, or null. `path` has no query
/// string: the caller cut it, and sets the branch quota for its table.
/// Inline: it runs three times for a request that saves, and as a call of
/// its own it cost 150 instructions of one, twice what is left of it.
pub inline fn find(comptime routes: anytype, method: http.Method, path: []const u8) ?Found {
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
    inline for (routes, 0..) |route, index| {
        if (method == route.method) {
            if (parse.match_route(path, route.pattern)) |params| {
                // Pair: with an id, or a pattern that has none, `find`
                // had this route.
                assert(parse.route_params_id(&params) == null);
                return .{ .index = index, .text = params.get("id").? };
            }
        }
    }
    return null;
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
