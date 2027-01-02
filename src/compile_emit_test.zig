//! What the application's `compile_emit.zig` writes a second time because
//! it imports nothing of the server, held to the server's own on the same
//! inputs: the registry's checksum and the order of the routes. And a path
//! as the project file imports it, held to the standard library's.

const std = @import("std");
const testing = std.testing;
const PRNG = @import("stdx").PRNG;
const protocol = @import("dte/protocol.zig");
const route_table = @import("dte/route_table.zig");
const compile = @import("compile");

const emit = compile.emit;
const OperationEntry = compile.scan.OperationEntry;

test "compile emit: the registry's checksum is the server's" {
    var prng = PRNG.from_seed_testing();
    for (0..200) |round| {
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        const count: usize = if (round == 0) 1 else prng.range_inclusive(usize, 1, 40);
        const registry = try arena.alloc(OperationEntry, count);
        const entries = try arena.alloc(protocol.RegistryEntry, count);
        var value: u16 = 0;
        for (registry, entries) |*entry, *server| {
            // The longest name there may be is among them.
            const name = try arena.alloc(u8, if (prng.boolean())
                prng.range_inclusive(usize, 1, 40)
            else
                compile.scan.name_bytes_max);
            for (name) |*char| char.* = prng.range_inclusive(u8, 'a', 'z');
            entry.* = .{ .name = name, .value = value };
            server.* = .{ .name = name, .value = value };
            // Both bytes of a number are reached.
            value += prng.range_inclusive(u16, 1, 900);
        }
        try testing.expectEqual(
            protocol.registry_checksum_entries(entries),
            emit.registry_checksum(registry),
        );
    }
}

test "compile emit: the order of the routes is the server's" {
    const patterns = patterns: {
        const more = [_][]const u8{
            "/orders",      "/orders/",     "/orders/:id", "/orders/new", "/a/:x/:y",
            "/a/b/:y",      "/a/:x/c",      "/:shop",      "/:shop/a",    "//a",
            "/a//:x",       "/a:b",         "/a:b/:c",     "/:",          "/a/b/c/d/e/f",
            "/:a/:b/:c/:d", "/orders/:ref",
        };
        var all: [more.len + route_table.vector_routes.len][]const u8 = undefined;
        for (more, all[0..more.len]) |from, *to| to.* = from;
        for (route_table.vector_routes, all[more.len..]) |route, *to| to.* = route.pattern;
        break :patterns all;
    };
    for (patterns) |a| for (patterns) |b| {
        errdefer std.debug.print("{s} {s}\n", .{ a, b });
        try testing.expectEqual(route_table.before(a, b), emit.route_before(a, b));
    };
}

test "compile emit: a path as it is imported is the standard library's" {
    const cwd = try std.process.getCwdAlloc(testing.allocator);
    defer testing.allocator.free(cwd);

    const names = [_][]const u8{
        ".",    "src",         "src/a.zig", "framework", "framework/b", "./src/../src/a.zig",
        "../x", "../x/a.zig",  "/var",      "/var/a/b",  "/",           "src/../../y/a.zig",
        "srca", "src/a/b.zig",
    };
    for (names) |folder| for (names) |path| {
        errdefer std.debug.print("{s} {s}\n", .{ folder, path });
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        try testing.expectEqualStrings(
            try std.fs.path.relative(arena, folder, path),
            try emit.path_from(arena, .{ .path = folder, .root = cwd }, path),
        );
    };
    // With no folder the program runs in, a project's own paths are said
    // the same.
    for (names[1..5]) |folder| for (names[1..6]) |path| {
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        try testing.expectEqualStrings(
            try emit.path_from(arena, .{ .path = folder, .root = cwd }, path),
            try emit.path_from(arena, .{ .path = folder, .root = "/" }, path),
        );
    };
}
