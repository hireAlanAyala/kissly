//! Tests of one file's facts from that file alone (`compile_read.zig`):
//! they are what the whole scan makes of it, for every Zig project of the
//! repository, and the plans made from them are the scan's.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const annotation_placement = @import("annotation_placement.zig");
const compile_facts_scan = @import("compile_facts_scan.zig");
const compile_read = @import("compile_read.zig");
const diagnostic = @import("build_diagnostic.zig");
const protocol = @import("dte/protocol.zig");
const facts = @import("compile").facts;
const scan_test = @import("compile_facts_scan_test.zig");

const PRNG = @import("stdx").PRNG;
const Reading = scan_test.Reading;
const ZigPlacement = annotation_placement.ZigPlacement;

/// What reading each file by itself gives, and then the plans of them all,
/// is what the scan of `reading` gives: fact for fact, by their hashes.
/// Returns the project, which was made of files read alone.
fn expect_scan(
    arena: std.mem.Allocator,
    reading: *Reading,
    zig: ZigPlacement,
) !facts.Project {
    const scan = try reading.scan(zig);
    const whole = try compile_facts_scan.project_of_scan(arena, &scan);
    const files = try arena.alloc(facts.File, whole.files.len);
    for (whole.files, files) |*expected, *file| {
        const source = for (reading.files.items) |source| {
            if (std.mem.eql(u8, source.path, expected.path)) break source;
        } else unreachable;
        file.* = try facts_expect(arena, whole.options.zig, source.path, source.content);
        var own = expected.*;
        own.facts = facts.facts_own(own.facts);
        errdefer std.debug.print("{s}: another's\n", .{file.path});
        try testing.expectEqualDeep(own, file.*);
        try testing.expectEqual(own.hash(), file.hash());
    }
    const project = try compile_read.plans_of(arena, &.{
        .files = files,
        .registry = whole.registry,
        .options = whole.options,
    });
    try testing.expectEqual(whole.files.len, project.files.len);
    for (whole.files, project.files) |*expected, *file| {
        try testing.expectEqualDeep(expected.facts, file.facts);
        try testing.expectEqual(expected.hash(), file.hash());
    }
    return project;
}

/// The facts of a file in which nothing is refused.
fn facts_expect(
    arena: std.mem.Allocator,
    zig: @FieldType(facts.Options, "zig"),
    path: []const u8,
    text: []const u8,
) !facts.File {
    const read = try compile_read.file_read(arena, zig, path, text);
    for (read.refused.errors_slice()) |*refused| {
        std.debug.print("{s}: {s}\n", .{ path, @tagName(refused.kind) });
    }
    try testing.expectEqual(0, read.refused.errors_total);
    return read.file.?;
}

/// How many facts of `kind` the project has.
fn count_of(project: *const facts.Project, kind: facts.Kind) u32 {
    var count: u32 = 0;
    for (project.files) |file| {
        for (file.facts) |fact| count += @intFromBool(fact.kind == kind);
    }
    return count;
}

// Each of them has every action's phases in one file: a route and its
// prefetch in two are in the tests below, by hand. And what none of them has
// is on neither side here: the last test counts that the hand-written ones
// hold each thing a plan is made of.
test "compile read: each file of the repository's Zig projects, alone and as scanned" {
    for ([_]struct { []const u8, ZigPlacement }{
        .{ "examples/first-app-zig/src", .process },
        .{ "packages/compiler/src", .process },
        .{ "packages/zig/app/src", .process },
        .{ "packages/zig/kit_app/src", .process },
        .{ "packages/zig/test/replay/src", .process },
        .{ "src/testdata/zig_workers/src", .process },
        .{ "templates/zig/src", .process },
        // The server runs these: their facts are fewer, and have no plan.
        .{ "examples/ecommerce-zig/handlers", .server },
    }) |case| {
        const path, const zig = case;
        errdefer std.debug.print("in {s}\n", .{path});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        var reading = Reading.init(arena);
        try reading.folder_add(path);
        const project = try expect_scan(arena, &reading, zig);
        // Not a folder that was moved and is empty now.
        try testing.expect(count_of(&project, .annotation) >= 4);
        const asked = count_of(&project, .asked);
        try testing.expectEqual(asked, count_of(&project, .plan));
        if (zig == .server) try testing.expectEqual(0, asked) else try testing.expect(asked > 0);
    }
}

const route_followed =
    \\// [route] .get_order
    \\// match GET /orders/:id
    \\// query page
    \\pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    \\    return t.Message.init(.get_order, params.get("id"), Data{
    \\        .page = params.get("page") orelse "1", .other = made(),
    \\    });
    \\}
    \\
;

const route_built =
    \\// [route] .get_order
    \\// match GET /orders/:id
    \\// query page
    \\pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    \\    return made(params);
    \\}
    \\
;

/// A worker, and what it names.
const workers = @embedFile("testdata/zig_workers/src/jobs.zig");

const route_rest =
    \\pub const Prefetch = struct { order: ?Row, lines: []const Row };
    \\const Row = struct { name: []const u8 };
    \\pub const Status = enum { ok, not_found };
    \\pub const Context = t.HandlerContext(Prefetch, Data, Status);
    \\// [prefetch] .get_order
    \\pub fn prefetch(ctx: t.RequestContext(Data), storage: *t.Storage) t.Queries(Prefetch) {
    \\    return .{
    \\        .lines = storage.query_all(Row, 20, "SELECT name FROM lines LIMIT ?1 OFFSET ?2",
    \\            .{ 20, ctx.data.page }),
    \\        .order = storage.query(Row, "SELECT name FROM orders WHERE id = ?1", .{ctx.id}),
    \\    };
    \\}
    \\// [handle] .get_order
    \\pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    \\    if (ctx.prefetched.order == null) return .{ .status = .not_found };
    \\    return .{ .status = .ok };
    \\}
    \\// [render] .get_order
    \\pub fn render(_: Context, page: *t.Page) void {
    \\    page.html("<p>x</p>", .{});
    \\}
    \\
;

fn split_project(arena: std.mem.Allocator, rest: []const u8, route: ?[]const u8) !facts.Project {
    var reading = Reading.init(arena);
    try reading.file_add("src/rest.zig", rest);
    if (route) |text| try reading.file_add("src/route.zig", text);
    return expect_scan(arena, &reading, .process);
}

test "compile read: a route and its prefetch in two files" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const followed = try split_project(arena, route_rest, route_followed);
    const built = try split_project(arena, route_rest, route_built);
    const beside = try split_project(arena, route_rest ++ route_followed, null);

    // The prefetch's file says the same whatever the other holds, and so do
    // the parameters it asks with; the plan does not.
    const rest = followed.files[0];
    try testing.expectEqualStrings("src/rest.zig", rest.path);
    const own = facts.facts_own(rest.facts);
    try testing.expectEqualDeep(own, facts.facts_own(built.files[0].facts));
    try testing.expectEqual(.one_trip, plan_of(&followed));
    try testing.expectEqual(.route, plan_of(&built));
    try testing.expectEqual(.one_trip, plan_of(&beside));
    var asked: u32 = 0;
    for (own) |*fact| {
        if (fact.kind == .asked) try testing.expectEqual(.queries, facts.asked_of(fact));
        asked += @intFromBool(fact.kind == .parameter);
    }
    try testing.expectEqual(3, asked);

    // What the server takes, in the order of the struct's fields: the id for
    // the order, and for its lines the number and the page with its fallback.
    for ([_]*const facts.Project{ &followed, &beside }) |project| {
        var taken: [3]facts.ServerParameter = undefined;
        var count: u32 = 0;
        for (project.files[0].facts) |*fact| {
            if (fact.kind != .server_parameter) continue;
            taken[count] = facts.server_parameter_of(fact);
            count += 1;
        }
        try testing.expectEqualDeep([_]facts.ServerParameter{
            .{ .source = .path_id },
            .{ .source = .literal, .literal = 20 },
            .{ .source = .query_parameter, .name = "page", .text = "1", .absent = .fallback },
        }, taken);
    }
    try testing.expectEqual(0, count_of(&built, .server_parameter));
    // The id and two fields of the one; of the other the id alone.
    try testing.expectEqual(3, count_of(&followed, .route_value));
    try testing.expectEqual(1, count_of(&built, .route_value));
}

fn plan_of(project: *const facts.Project) facts.Plan {
    var found: ?facts.Plan = null;
    for (project.files) |file| for (file.facts) |*fact| {
        if (fact.kind != .plan) continue;
        assert(found == null);
        found = facts.plan_of(fact);
    };
    return found.?;
}

const query_written = "storage.query(Row, \"SELECT name FROM a WHERE b = ?1\", .{ctx.id})";

/// A prefetch's body for each reason it is two trips by itself.
const reasons = [_]struct { []const u8, facts.Asked }{
    .{ "while (true) { return .{ .order = " ++ query_written ++ " }; }", .loop },
    .{ "return .{ .order = asked(storage) };", .database_given },
    .{
        "if (ctx.late) return other;\n    return .{ .order = " ++ query_written ++ " };",
        .sometimes,
    },
    .{ "return .{ .order = storage.query(Row, other, .{}) };", .sql_built },
    .{ "return .{ .order = storage.query(Row, \"SELECT 1\", .{ctx.now - 1}) };", .parameter },
    .{
        ("_ = " ++ query_written ++ ";\n    ") ** protocol.queries_ahead_max ++
            "return .{ .order = " ++ query_written ++ " };",
        .queries_many,
    },
    // One query more than the struct has fields.
    .{
        "_ = " ++ query_written ++ ";\n    return .{ .order = " ++ query_written ++ " };",
        .returned_object,
    },
};

/// `route_rest` with another body of its prefetch, which has one key.
fn reason_project(arena: std.mem.Allocator, body: []const u8) !facts.Project {
    const start = std.mem.indexOf(u8, route_rest, "    return .{\n").?;
    const end = std.mem.indexOfPos(u8, route_rest, start, "\n}\n").?;
    const text = try std.mem.concat(arena, u8, &.{
        "pub const One = struct { order: ?Row };\n",
        route_rest[0..start],
        "    ",
        body,
        route_rest[end..],
    });
    const queries = "t.Queries(Prefetch)";
    const one = try std.mem.replaceOwned(u8, arena, text, queries, "t.Queries(One)");
    return split_project(arena, one, route_followed);
}

test "compile read: a prefetch that is two trips by itself says why, and no query" {
    for (reasons) |case| {
        const body, const why = case;
        errdefer std.debug.print("of {s}\n", .{@tagName(why)});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const project = try reason_project(arena_state.allocator(), body);
        try testing.expectEqualStrings(@tagName(why), @tagName(plan_of(&project)));
        try testing.expectEqual(0, count_of(&project, .query));
        for (project.files[0].facts) |*fact| {
            if (fact.kind != .asked) continue;
            try testing.expectEqual(why, facts.asked_of(fact));
        }
    }
}

/// An action that is given no id, whose data has a value of each kind, and
/// whose prefetch asks with each that the server can give.
const every_value =
    \\pub const Prefetch = struct { address: []const Row, sent: ?Row };
    \\const Row = struct { name: []const u8 };
    \\pub const Status = enum { ok };
    \\pub const Context = t.HandlerContext(Prefetch, Data, Status);
    \\const Sent = struct { name: []const u8, note: ?[]const u8 = null };
    \\// [route] .search
    \\// match POST /shops/:shop/search
    \\// query word
    \\// query page
    \\// query sort
    \\pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    \\    const sent = std.json.parseFromSliceLeaky(Sent, memory, body, .{}) catch return null;
    \\    const word = params.get("word") orelse return null;
    \\    const sort = params.get("sort") orelse "";
    \\    return t.Message.init(.search, null, Data{
    \\        .shop = params.get("shop") orelse return null,
    \\        .word = word,
    \\        .page = params.get("page") orelse "1",
    \\        .sort = if (sort.len > 0) sort else "new",
    \\        .name = sent.name,
    \\        .note = sent.note orelse "",
    \\        .made = made(),
    \\    });
    \\}
    \\// [prefetch] .search
    \\pub fn prefetch(ctx: t.RequestContext(Data), storage: *t.Storage) t.Queries(Prefetch) {
    \\    return .{
    \\        .address = storage.query_all(Row, 20, "SELECT name FROM a WHERE b IN (?1,?2,?3,?4,?5)",
    \\            .{ ctx.data.shop, ctx.data.word, ctx.data.page, ctx.data.sort, 20 }),
    \\        .sent = storage.query(Row, "SELECT name FROM a WHERE b IN (?1, ?2, ?3, ?4, ?5, ?6)",
    \\            .{ ctx.data.name, ctx.data.note, ctx.now, ctx.visitor, ctx.user, ctx.id }),
    \\    };
    \\}
    \\// [handle] .search
    \\pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    \\    return .{ .status = .ok };
    \\}
    \\// [render] .search
    \\pub fn render(_: Context, page: *t.Page) void {
    \\    page.html("<p>x</p>", .{});
    \\}
    \\
;

/// What was in the facts compared, of all that decides a plan.
const Seen = struct {
    asked: std.EnumSet(facts.Asked) = .initEmpty(),
    plans: std.EnumSet(facts.Plan) = .initEmpty(),
    values: std.EnumSet(facts.RouteValue.Source) = .initEmpty(),
    value_absent: std.EnumSet(facts.ServerParameter.Absent) = .initEmpty(),
    parameters: std.EnumSet(facts.Parameter.Source) = .initEmpty(),
    taken: std.EnumSet(facts.ServerParameter.Source) = .initEmpty(),
    taken_absent: std.EnumSet(facts.ServerParameter.Absent) = .initEmpty(),

    fn project_add(seen: *Seen, project: *const facts.Project) void {
        for (project.files) |file| for (file.facts) |*fact| switch (fact.kind) {
            .asked => seen.asked.insert(facts.asked_of(fact)),
            .plan => seen.plans.insert(facts.plan_of(fact)),
            .route_value => {
                seen.values.insert(facts.route_value_of(fact).source);
                seen.value_absent.insert(facts.route_value_of(fact).absent);
            },
            .parameter => seen.parameters.insert(facts.parameter_of(fact).source),
            .server_parameter => {
                seen.taken.insert(facts.server_parameter_of(fact).source);
                seen.taken_absent.insert(facts.server_parameter_of(fact).absent);
            },
            else => {},
        };
    }
};

/// Every value of the enum but `without` is in `set`, and none of those is.
fn every_expect(set: anytype, comptime without: []const @TypeOf(set).Key) !void {
    for (std.enums.values(@TypeOf(set).Key)) |value| {
        const left_out = std.mem.indexOfScalar(@TypeOf(set).Key, without, value) != null;
        if (set.contains(value) != left_out) continue;
        std.debug.print("{s}: {s}\n", .{
            @tagName(value),
            if (left_out) "is seen, and was said never to be" else "no case here has it",
        });
        return error.CaseMissing;
    }
}

// A thing that no case has is the same alone and as scanned because it is in
// neither.
test "compile read: each thing a plan is made of is in a case above" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var seen: Seen = .{};
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ route_rest, route_followed },
        .{ route_rest, route_built },
        .{ every_value, null },
    }) |case| {
        const rest, const route = case;
        seen.project_add(&try split_project(arena, rest, route));
    }
    for (reasons) |case| seen.project_add(&try reason_project(arena, case[0]));

    try every_expect(seen.asked, &.{});
    // `keys` is of names a TypeScript prefetch gives in two ways.
    try every_expect(seen.plans, &.{.keys});
    try every_expect(seen.values, &.{});
    try every_expect(seen.value_absent, &.{});
    // A field of each item of a list (`ctx.data.items[].id`) is asked with in
    // TypeScript alone. A parameter that is not followed is of a write: a
    // prefetch that has one says `parameter` and no query.
    try every_expect(seen.parameters, &.{ .body_list, .not_followed });
    try every_expect(seen.taken, &.{.body_list});
    try every_expect(seen.taken_absent, &.{});
}

test "compile read: what is refused has no facts, and what another file may have is not" {
    const sdk = "const t = @import(\"kissly\");\n";
    const handle = sdk ++ "// [handle] .pay\n" ++
        "pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {\n";
    for ([_]struct { []const u8, ?diagnostic.Kind }{
        .{ "const a = 1;\n", null },
        .{ "", null },
        .{ "const a = \"\xff\";\n", .file_not_utf8 },
        .{ "// [handel] .pay\npub fn handle() void {}\n", .annotation_not_read },
        .{ handle ++ "    return .{ .status = chosen() };\n}\n", .status_not_literal },
        .{
            sdk ++ "pub fn help() void {\n    t.worker.charge(1, .{});\n}\n",
            .worker_used_outside_handle,
        },
        // There may be a worker of the name, in another file.
        .{
            handle ++ "    t.worker.charge(ctx.id, .{});\n    return .{ .status = .ok };\n}\n",
            null,
        },
    }) |case| {
        const text, const kind = case;
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        errdefer std.debug.print("of:\n{s}\n", .{text});
        const read = try compile_read.file_read(
            arena_state.allocator(),
            .process,
            "src/a.zig",
            text,
        );
        if (kind) |expected| {
            try testing.expectEqual(1, read.refused.errors_total);
            try testing.expectEqual(expected, read.refused.errors[0].kind);
            try testing.expectEqual(null, read.file);
        } else {
            try testing.expectEqual(0, read.refused.errors_total);
            try testing.expect(read.file != null);
        }
    }
}

test "compile read: another language's file is not read here" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const unread = compile_read.file_read(arena, .process, "src/a.ts", "");
    try testing.expectError(error.LanguageUnread, unread);
    const script: facts.File = .{
        .path = "src/a.ts",
        .language = .typescript,
        .bytes = 0,
        .text_hash = 0,
        .made_by = facts.made_by(),
        .facts = &.{},
    };
    try testing.expectError(error.LanguageUnread, compile_read.plans_of(arena, &.{
        .files = &.{script},
        .registry = &.{},
        .options = .{ .body_max = null, .zig = .process, .development = false },
    }));
}

// A file is read while it is written, so it may be any text. Each is read or
// refused, and reading it again gives the same.
test "compile read: a file that is damaged is read or refused" {
    var prng = PRNG.from_seed_testing();
    var refused: u32 = 0;
    var read_whole: u32 = 0;
    for ([_][]const u8{ route_rest ++ route_followed, workers }) |good| {
        for (0..200) |_| {
            var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena_state.deinit();

            const arena = arena_state.allocator();
            const text = try damaged(arena, &prng, good);
            errdefer std.debug.print("of:\n{s}\n", .{text});
            const read = try compile_read.file_read(arena, .process, "src/a.zig", text);
            try testing.expectEqual(read.file == null, read.refused.errors_total > 0);
            const file = read.file orelse {
                refused += 1;
                continue;
            };
            read_whole += 1;
            const again = try compile_read.file_read(arena, .process, "src/a.zig", text);
            try testing.expectEqual(file.hash(), again.file.?.hash());
            // And it can be kept: what is written is what is read back.
            const lists = try facts.json_lists(arena, &file, 65_535);
            try testing.expectEqualDeep(file.facts, try facts.json_read(arena, lists));
        }
    }
    try testing.expect(refused > 0);
    try testing.expect(read_whole > 0);
}

/// `good` with a part left out, said twice, or a byte changed.
fn damaged(arena: std.mem.Allocator, prng: *PRNG, good: []const u8) ![]const u8 {
    const a = prng.int_inclusive(usize, good.len);
    const b = prng.int_inclusive(usize, good.len);
    const start = @min(a, b);
    const end = @max(a, b);
    return switch (prng.int_inclusive(u32, 4)) {
        0 => good[0..end],
        1 => std.mem.concat(arena, u8, &.{ good[0..start], good[end..] }),
        2 => std.mem.concat(arena, u8, &.{ good[0..end], good[start..] }),
        // A few bytes left out, which is nearer to what is written.
        3 => std.mem.concat(arena, u8, &.{ good[0..start], good[@min(good.len, start + 3)..] }),
        4 => text: {
            const text = try arena.dupe(u8, good);
            if (start < text.len) text[start] = "{}();.\"/ \n\xc3"[prng.int_inclusive(usize, 9)];
            break :text text;
        },
        else => unreachable,
    };
}
