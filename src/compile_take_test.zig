//! Tests of the lists made of facts (`packages/compiler/src/compile_take.zig`):
//! whatever `json_read` lets in is refused by `takeable` or taken without
//! stopping, and every list a reader makes is takeable.

const std = @import("std");
const testing = std.testing;
const PRNG = @import("stdx").PRNG;

const compile = @import("compile");
const facts = compile.facts;
const take = compile.take;
const compile_facts_scan = @import("compile_facts_scan.zig");
const scan_test = @import("compile_facts_scan_test.zig");

const Fact = facts.Fact;

/// A list as `json_read` takes it, whatever its facts are: what
/// `facts.json_write` writes, without its asserts. The raw fields are
/// written here and below, which no other file may: a list nobody made.
pub fn list_text(arena: std.mem.Allocator, list: []const Fact) ![]const u8 {
    var text = std.ArrayList(u8).init(arena);
    const w = text.writer();
    try w.writeByte('[');
    for (list, 0..) |*fact, seq| {
        if (seq > 0) try w.writeByte(',');
        try w.print("[{d},{d},{d},{d},{d},", .{
            seq,                 @intFromEnum(fact.kind), @intFromEnum(fact.lifecycle),
            @field(fact, "how"), @field(fact, "flags"),
        });
        if (fact.under == facts.none) try w.writeAll("null") else try w.print("{d}", .{fact.under});
        try w.print(",{d},{d},{d},{d}", .{ fact.start, fact.end, fact.line, fact.number });
        for ([_][]const u8{ fact.action, fact.name, fact.text }) |one| {
            try w.writeByte(',');
            try std.json.encodeJsonString(one, .{}, w);
        }
        try w.writeByte(']');
    }
    try w.writeByte(']');
    return text.items;
}

/// `good` with a few of its facts changed, left out, said twice or moved.
pub fn damaged(arena: std.mem.Allocator, prng: *PRNG, good: []const Fact) ![]const Fact {
    var list = std.ArrayList(Fact).init(arena);
    try list.appendSlice(good);
    for (0..prng.range_inclusive(u32, 1, 3)) |_| {
        if (list.items.len < 2) break;
        const spot = prng.index(list.items);
        const fact = &list.items[spot];
        const other = list.items[prng.index(list.items)];
        switch (prng.int_inclusive(u32, 11)) {
            0 => fact.kind = other.kind,
            1 => fact.lifecycle = prng.enum_uniform(facts.Lifecycle),
            2 => @field(fact, "how") = prng.int_inclusive(u8, 9),
            3 => @field(fact, "flags") = prng.int_inclusive(u8, 7),
            4 => fact.under = if (prng.boolean())
                facts.none
            else
                @intCast(prng.index(list.items[0 .. spot + 1])),
            5 => fact.number = prng.int_inclusive(u32, 5),
            6 => fact.action = other.action,
            7 => fact.name = other.name,
            8 => fact.text = other.text,
            9 => _ = list.orderedRemove(spot),
            // Right after it: what both are under stays where it is.
            10 => {
                // Made room first: the list may move, and what is in it too.
                _ = try list.addManyAt(spot + 1, 1);
                list.items[spot + 1] = list.items[spot];
            },
            11 => std.mem.swap(Fact, fact, &list.items[@min(spot + 1, list.items.len - 1)]),
            else => unreachable,
        }
    }
    return list.items;
}

fn project_of(list: []const Fact) facts.File {
    return .{
        .path = "src/a.zig",
        .language = .zig,
        .bytes = std.math.maxInt(u32),
        .text_hash = 0,
        .made_by = facts.made_by(),
        .facts = list,
    };
}

test "compile take: a list that is let in is refused or taken" {
    var prng = PRNG.from_seed_testing();
    var bases_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer bases_state.deinit();

    const bases_arena = bases_state.allocator();
    var bases = std.ArrayList([]const Fact).init(bases_arena);
    for ([_][]const u8{
        "src/testdata/zig_workers/src", "packages/zig/kit_app/src",
        "examples/first-app/src",       "packages/compiler/src",
    }) |path| {
        var reading = scan_test.Reading.init(bases_arena);
        try reading.folder_add(path);
        const scan = try reading.scan(.process);
        const project = try compile_facts_scan.project_of_scan(bases_arena, &scan);
        for (project.files) |*file| {
            try testing.expect(take.takeable(file.facts));
            if (file.facts.len > 1) try bases.append(file.facts);
        }
    }

    var refused_read: u32 = 0;
    var refused_take: u32 = 0;
    var taken: u32 = 0;
    for (0..2000) |_| {
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        const base = bases.items[prng.index(bases.items)];
        const text = try list_text(arena, try damaged(arena, &prng, base));
        const list = facts.json_read(arena, &.{text}) catch |err| switch (err) {
            error.FactsDamaged => {
                refused_read += 1;
                continue;
            },
            error.OutOfMemory => return err,
        };
        if (!take.takeable(list)) {
            refused_take += 1;
            continue;
        }
        taken += 1;
        errdefer std.debug.print("of: {s}\n", .{text});
        const file = project_of(list);
        const scan = try take.scan_of_project(arena, &.{
            .files = &.{file},
            .registry = &.{},
            .options = .{ .body_max = null, .zig = .process, .development = false },
        }, &.{file.path});
        var annotations: usize = 0;
        for (list) |*fact| annotations += @intFromBool(fact.kind == .annotation);
        try testing.expectEqual(annotations, scan.annotations.len);
    }
    // Each of the three ends is one that lists reach.
    try testing.expect(refused_read > 0);
    try testing.expect(refused_take > 0);
    try testing.expect(taken > 0);
}

/// A place in a list written by hand: what it is of, and under which fact.
fn at(lifecycle: facts.Lifecycle, under: u32) facts.Place {
    return .{
        .lifecycle = lifecycle,
        .under = under,
        .start = 0,
        .end = 3,
        .line = 1,
        .action = "one",
    };
}

fn annotation(lifecycle: facts.Lifecycle, binds: facts.Annotation.Binds) Fact {
    return facts.annotation_fact(at(lifecycle, facts.none), .{
        .binds = binds,
        .comment_refused = false,
        .function = if (binds == .function) "one" else "",
    });
}

fn function(lifecycle: facts.Lifecycle) Fact {
    return facts.function_fact(at(lifecycle, 0), .{
        .name = "one",
        .body_start = 2,
        .exported = true,
        .asynchronous = false,
        .expression = false,
    });
}

fn directive(lifecycle: facts.Lifecycle, what: facts.Directive.What, name: []const u8) Fact {
    return facts.directive_fact(at(lifecycle, 0), .{ .what = what, .name = name, .text = "/a" });
}

fn query(under: u32, gives: facts.Query.Gives, values: ?u32) Fact {
    return facts.query_fact(at(.prefetch, under), .{
        .gives = gives,
        .sql = "SELECT 1",
        .word = "select",
        .plain = true,
        .values = values,
    });
}

fn key(under: u32, order: u32) Fact {
    return facts.key_fact(at(.prefetch, under), .{ .name = "a", .order = order, .gives = .row });
}

fn call(lifecycle: facts.Lifecycle) Fact {
    return facts.call_fact(at(lifecycle, 1), .{ .what = .action, .name = "two" });
}

fn field(lifecycle: facts.Lifecycle) Fact {
    return facts.declared_fact(at(lifecycle, 1), .{ .what = .data_field, .name = "a" });
}

fn value(under: u32) Fact {
    return facts.route_value_fact(at(.route, under), .{ .source = .no_id });
}

test "compile take: each thing the lists are made on is asked" {
    const top = facts.none;
    const a_prefetch = [_]Fact{ annotation(.prefetch, .function), function(.prefetch) };
    const a_route = [_]Fact{ annotation(.route, .function), function(.route) };
    const a_worker = [_]Fact{ annotation(.worker, .function), function(.worker) };
    const a_handle = [_]Fact{ annotation(.handle, .function), function(.handle) };
    const asks = [_]Fact{facts.asked_fact(at(.prefetch, 1), .queries)};
    const plans = [_]Fact{facts.plan_fact(at(.prefetch, 1), .one_trip)};
    const by_id = [_]Fact{facts.parameter_fact(at(.prefetch, 3), .{ .source = .id })};
    const from_path = [_]Fact{
        facts.server_parameter_fact(at(.prefetch, 3), .{ .source = .path_id }),
    };
    const matches = [_]Fact{directive(.route, .match, "get")};
    const fails = [_]Fact{directive(.worker, .failed, "two")};
    var of_another = function(.prefetch);
    of_another.action = "two";
    var under_last = function(.handle);
    under_last.under = 0;

    const Case = struct { list: []const Fact, takes: bool };
    const cases = [_]Case{
        .{ .takes = true, .list = &.{} },
        .{ .takes = true, .list = &(a_prefetch ++ asks ++ .{ query(2, .row, 0), key(3, 0) } ++
            .{key(1, 0)}) },
        .{ .takes = true, .list = &(a_prefetch ++ asks ++ .{query(2, .row, 1)} ++ by_id ++
            .{key(3, 0)}) },
        .{ .takes = true, .list = &(a_prefetch ++ plans ++ .{query(2, .row, 1)} ++ by_id ++
            from_path ++ .{key(3, 0)}) },
        .{ .takes = true, .list = &(a_route ++ matches ++ .{directive(.route, .query, "q")} ++
            .{ value(1), field(.route), value(5) }) },
        .{ .takes = true, .list = &(a_worker ++ fails ++ .{call(.worker)}) },

        // A function exactly when its annotation binds one, and one.
        .{ .takes = false, .list = &.{annotation(.handle, .function)} },
        .{ .takes = false, .list = &.{ annotation(.handle, .skipped), function(.handle) } },
        .{ .takes = false, .list = &(a_handle ++ .{function(.handle)}) },
        // A phase, and a fact of an annotation's own action, before the next.
        .{ .takes = false, .list = &.{facts.annotation_fact(at(.none, top), .{
            .binds = .none,
            .comment_refused = false,
            .function = "",
        })} },
        .{ .takes = false, .list = &.{ annotation(.prefetch, .function), of_another } },
        .{ .takes = false, .list = &.{
            annotation(.handle, .function), annotation(.render, .skipped), under_last,
        } },
        .{ .takes = false, .list = &.{facts.declared_fact(at(.none, top), .{
            .what = .context_type,
            .name = "a",
        })} },
        // Of a route: one address, one of the methods, and its `// query`
        // after it.
        .{ .takes = false, .list = &(a_route ++ matches ++ matches) },
        .{ .takes = false, .list = &(a_route ++ .{directive(.route, .match, "fetch")}) },
        .{ .takes = false, .list = &(a_route ++ .{directive(.route, .query, "q")} ++ matches) },
        // What it gives: one id, and after it each field with one value.
        .{ .takes = false, .list = &(a_route ++ .{ value(1), value(1) }) },
        .{ .takes = false, .list = &(a_route ++ .{ value(1), field(.route) }) },
        .{ .takes = false, .list = &(a_route ++ .{ value(1), field(.route) } ++
            .{ value(3), value(3) }) },
        .{ .takes = false, .list = &(a_route ++ .{ field(.route), value(2) }) },
        .{ .takes = false, .list = &(a_route ++ .{ field(.route), value(2), value(1) }) },
        .{ .takes = false, .list = &(a_route ++ .{ value(1), facts.declared_fact(
            at(.route, 1),
            .{ .what = .context_type, .name = "a" },
        ), value(3) }) },
        .{ .takes = false, .list = &(a_prefetch ++ .{value(1)}) },
        // A hint more than an annotation has room for.
        .{ .takes = false, .list = &(a_prefetch ++
            [_]Fact{directive(.prefetch, .parameter_hint, "a")} **
                (compile.scan.max_annotation_param_hints + 1)) },
        // A worker's: its `// failed` before what its body calls.
        .{ .takes = false, .list = &(a_worker ++ .{call(.worker)} ++ fails) },
        .{ .takes = false, .list = &(a_handle ++ .{directive(.handle, .failed, "two")}) },
        .{ .takes = false, .list = &(a_handle ++ .{call(.handle)}) },
        // A status is a handle's.
        .{ .takes = false, .list = &(a_worker ++
            .{facts.status_fact(at(.worker, 1), .{ .name = "ok" })}) },
        // What a prefetch asks: once, and queries only where it says so.
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ asks) },
        .{ .takes = false, .list = &(a_prefetch ++ plans ++ plans) },
        .{ .takes = false, .list = &(a_handle ++ .{facts.asked_fact(at(.handle, 1), .queries)}) },
        .{ .takes = false, .list = &(a_handle ++ .{facts.plan_fact(at(.handle, 1), .loop)}) },
        .{ .takes = false, .list = &(a_prefetch ++ .{facts.asked_fact(at(.prefetch, 1), .loop)} ++
            .{ query(2, .row, 0), key(3, 0) }) },
        .{ .takes = false, .list = &(a_prefetch ++ .{facts.plan_fact(at(.prefetch, 1), .loop)} ++
            .{ query(2, .row, 0), key(3, 0) }) },
        // A query reads, with each value it says it is given, and one name.
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{ query(2, .write, 0), key(3, 0) }) },
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{
            query(2, .row, null), key(3, 0),
        }) },
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{ query(2, .row, 1), key(3, 0) }) },
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{query(2, .row, 0)}) },
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{query(2, .row, 1)} ++
            .{facts.parameter_fact(at(.prefetch, 3), .{ .source = .not_followed })} ++
            .{key(3, 0)}) },
        // Where the server takes a value from is the plan's to say.
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{query(2, .row, 1)} ++ by_id ++
            from_path ++ .{key(3, 0)}) },
        .{ .takes = false, .list = &(a_prefetch ++ plans ++ .{query(2, .row, 1)} ++ by_id ++
            .{key(3, 0)}) },
        // The names it returns, in order, none left out. Nobody else's.
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{key(1, 1)}) },
        .{ .takes = false, .list = &(a_prefetch ++ asks ++ .{ key(1, 0), key(1, 0) }) },
        .{ .takes = false, .list = &(a_handle ++ .{facts.key_fact(at(.handle, 1), .{
            .name = "a",
            .order = 0,
            .gives = .row,
        })}) },
        // A file's own facts are before the project's.
        .{ .takes = false, .list = &(a_prefetch ++ plans ++ asks) },
    };
    for (cases, 0..) |case, index| {
        errdefer std.debug.print("case {d}\n", .{index});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        // Each is one the JSON lets in, so that it is refused here and not there.
        const arena = arena_state.allocator();
        const list = try facts.json_read(arena, &.{try list_text(arena, case.list)});
        try testing.expectEqual(case.list.len, list.len);
        try testing.expectEqual(case.takes, take.takeable(list));
        if (!case.takes) continue;
        const file = project_of(list);
        _ = try take.scan_of_project(arena, &.{
            .files = &.{file},
            .registry = &.{},
            .options = .{ .body_max = null, .zig = .process, .development = false },
        }, &.{file.path});
    }
}
