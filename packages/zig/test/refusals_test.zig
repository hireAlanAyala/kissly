//! What the adapter refuses, and in what words: a CALL that is not whole
//! or not built yet, rows and data that are not of an action's types, and
//! what an action asks past its limits. After each the process answers
//! the next CALL, its memory as it was before the first.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");
const adapter = @import("adapter");
const t = @import("kissly");
const app = @import("actions").actions;

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;

const wire = protocol.wire;

const get_item = @intFromEnum(project.Operation.get_item);
const add_note = @intFromEnum(project.Operation.add_note);
const item_columns = [_][]const u8{ "name", "price_cents", "weight", "sold_out" };

// =====================================================================
// The CALL
// =====================================================================

test "refused: a CALL that is not built here, or is none" {
    try bytes.failure_expect("charge_payment", "", .call_unreadable, "`charge_payment` is not " ++
        "built in the Zig sidecar, or is no CALL of this protocol");
    try bytes.failure_expect("", "", .call_unreadable, "`` is not " ++
        "built in the Zig sidecar, or is no CALL of this protocol");
    try bytes.failure_expect("submitted_prefetch", "", .call_unreadable, "submitted_prefetch " ++
        "is not built in the Zig sidecar: it runs no worker, and none submits an action");
}

test "refused: a context that is none, and one with no visitor" {
    const words = "the CALL's context is not one: its time, who asks, its seed and its order";
    var call: Bytes = .{};
    call.route_prefetch(0, 0, "/items/" ++ bytes.id_text, "");
    for (0..wire.operation_context_size) |size| {
        const args = call.slice()[0..size];
        try bytes.failure_expect("route_prefetch", args, .call_unreadable, words);
    }
    // A seed of zeros is no seed.
    @memset(call.buffer[40..72], 0);
    try bytes.failure_expect("route_prefetch", call.slice(), .call_unreadable, words);

    var none: Bytes = .{};
    none.context_of(0, 0);
    try bytes.failure_expect(
        "handle_render",
        none.slice(),
        .call_unreadable,
        "handle_render: no visitor. A cron's run and an action a worker submits are " ++
            "not built in the Zig sidecar",
    );
}

test "refused: args that end early, or go on" {
    var route: Bytes = .{};
    route.route_prefetch(0, 2, "/notes", "{\"name\":\"N\"}");
    var handle: Bytes = .{};
    item_call(&handle, "{}");
    item_row(&handle);
    var one: Bytes = .{};
    one_trip_call(&one);
    for ([_]struct { []const u8, *Bytes }{
        .{ "route_prefetch", &route }, .{ "handle_render", &handle }, .{ "handle_render", &one },
    }) |case| {
        const name, const call = case;
        const whole = try bytes.answer(name, call.slice());
        try testing.expectEqual(wire.ResultFlag.success, whole.flag);
        for (wire.operation_context_size..call.used) |size| {
            const result = try bytes.answer(name, call.slice()[0..size]);
            try testing.expectEqual(wire.ResultFlag.failure, result.flag);
            const failure = wire.parse_failure(result.data) orelse return error.TestNoFailure;
            try testing.expectEqual(wire.FailureClass.call_unreadable, failure.class);
        }
        call.raw(&.{0});
    }
    try bytes.failure_expect(
        "route_prefetch",
        route.slice(),
        .call_unreadable,
        "route_prefetch: its args of 116 bytes are not one request's",
    );
    try bytes.failure_expect("handle_render", handle.slice(), .call_unreadable, "[prefetch] " ++
        ".get_item: the CALL has 1 bytes after its rows");
}

test "refused: a method that is none" {
    var method: Bytes = .{};
    method.route_prefetch(0, 9, "/notes", "{\"name\":\"N\"}");
    try bytes.failure_expect(
        "route_prefetch",
        method.slice(),
        .call_unreadable,
        "route_prefetch: unknown method 9",
    );
}

test "refused: a second trip with a section that is not built" {
    const Section = enum { params, packs };
    for ([_]struct { Section, []const u8 }{
        .{ .params, "handle_render: parameters and no route section" },
        .{ .packs, "handle_render: packed files are not built in the Zig sidecar" },
    }) |case| {
        const section, const words = case;
        var call: Bytes = .{};
        call.context(0);
        call.int(u16, get_item, .big);
        call.int(u128, bytes.id, .little);
        call.sized(""); // No route section.
        call.sized(if (section == .params) "\x00" else "");
        call.sized("{}");
        call.sized(if (section == .packs) "\x00" else "");
        call.raw(&.{0});
        try bytes.failure_expect("handle_render", call.slice(), .call_unreadable, words);
    }
    var unknown: Bytes = .{};
    unknown.handle_render(0, 77, 0, "{}");
    try bytes.failure_expect(
        "handle_render",
        unknown.slice(),
        .call_unreadable,
        "handle_render: the action number 77 has no handlers in this sidecar",
    );
}

// =====================================================================
// The rows and the data
// =====================================================================

fn item_call(call: *Bytes, data: []const u8) void {
    call.handle_render(0, get_item, bytes.id, data);
}

fn item_row(call: *Bytes) void {
    call.raw(&.{1});
    call.rows(&item_columns, 1);
    call.cell(.{ .text = "Mug" });
    call.cell(.{ .integer = 5 });
    call.cell(.{ .float = 0.5 });
    call.cell(.{ .integer = 1 });
}

test "refused: columns that are not the row's fields" {
    for ([_]struct { []const []const u8, []const u8 }{
        .{
            &.{ "name", "price_cents", "weight", "sold" },
            "[prefetch] .get_item: `item`: the read gives a column `sold`, and the row's type " ++
                "has no such field",
        },
        .{
            &.{ "name", "price_cents", "weight" },
            "[prefetch] .get_item: `item`: the row's type has a field `sold_out`, and the read " ++
                "gives no such column",
        },
        .{
            &.{ "name", "price_cents", "name", "sold_out" },
            "[prefetch] .get_item: `item`: the read gives the column `name` twice",
        },
    }) |case| {
        const columns, const words = case;
        // Held to the type when there is no row too.
        var call: Bytes = .{};
        item_call(&call, "{}");
        call.raw(&.{1});
        call.rows(columns, 0);
        try bytes.failure_expect("handle_render", call.slice(), .threw, words);
    }
}

test "refused: a cell that is not of its field's type" {
    for ([_]struct { u8, wire.Value, []const u8 }{
        .{ 0, .null, "`name` of row 1 is NULL, and its field is a []const u8: make it optional" },
        .{ 0, .{ .integer = 7 }, "`name` of row 1 is 7, which is no []const u8" },
        .{ 1, .{ .integer = -1 }, "`price_cents` of row 1 is -1, which is no u32" },
        .{ 1, .{ .integer = 1 << 32 }, "`price_cents` of row 1 is 4294967296, which is no u32" },
        .{ 1, .{ .float = 5.0 }, "`price_cents` of row 1 is a float, which is no u32" },
        .{ 1, .{ .text = "5" }, "`price_cents` of row 1 is a text of 1 bytes, which is no u32" },
        // Past 2^53 a float is another number.
        .{ 2, .{ .integer = (1 << 53) + 1 }, "`weight` of row 1 is 9007199254740993, which is " ++
            "no ?f64" },
        .{ 3, .{ .integer = 2 }, "`sold_out` of row 1 is 2, which is no bool" },
        .{ 3, .{ .blob = "ab" }, "`sold_out` of row 1 is a blob of 2 bytes, which is no bool" },
    }) |case| {
        const column, const value, const words = case;
        var call: Bytes = .{};
        item_call(&call, "{}");
        call.raw(&.{1});
        call.rows(&item_columns, 1);
        const whole = [_]wire.Value{
            .{ .text = "Mug" }, .{ .integer = 5 }, .{ .float = 0.5 }, .{ .integer = 1 },
        };
        for (whole, 0..) |cell, index| call.cell(if (index == column) value else cell);
        var said: [300]u8 = undefined;
        try bytes.failure_expect("handle_render", call.slice(), .threw, try std.fmt.bufPrint(
            &said,
            "[prefetch] .get_item: `item`: the column {s}",
            .{words},
        ));
    }
}

test "refused: an id in a list that is none, its row told" {
    for ([_][]const u8{ "none", "0" ** 32, "0102030405060708090A0B0C0D0E0F10" }) |id_text| {
        var call: Bytes = .{};
        call.handle_render(0, add_note, 0, "{\"name\":\"N\",\"pinned\":false,\"parent\":null}");
        call.raw(&.{1});
        call.rows(&.{ "id", "name" }, 2);
        for ([_][]const u8{ bytes.id_text, id_text }) |each| {
            call.cell(.{ .text = each });
            call.cell(.{ .text = "a" });
        }
        var said: [300]u8 = undefined;
        try bytes.failure_expect("handle_render", call.slice(), .threw, try std.fmt.bufPrint(
            &said,
            "[prefetch] .add_note: `notes`: the column `id` of row 2 is a text of {d} bytes, " ++
                "which is no id of 32 lowercase hex digits (u128)",
            .{id_text.len},
        ));
    }
}

test "refused: more rows than there is room for, and row sets that are not the reads" {
    var many: Bytes = .{};
    many.handle_render(0, add_note, 0, "{\"name\":\"N\",\"pinned\":false,\"parent\":null}");
    many.raw(&.{1});
    many.rows(&.{ "id", "name" }, 5);
    try bytes.failure_expect("handle_render", many.slice(), .limit, "[prefetch] .add_note: " ++
        "`notes`: 5 rows, and its storage.query_all gives at most 4: give the SQL a LIMIT of " ++
        "no more");

    // As many as there may be, and no bytes for them: it ends early.
    var short: Bytes = .{};
    short.handle_render(0, add_note, 0, "{\"name\":\"N\",\"pinned\":false,\"parent\":null}");
    short.raw(&.{1});
    short.rows(&.{ "id", "name" }, 4);
    const at_rows = short.used;
    var words: [200]u8 = undefined;
    const said_short = try std.fmt.bufPrint(&words, "[prefetch] .add_note: `notes`: its rows " ++
        "cannot be read, at byte {d} of the CALL's args", .{at_rows});
    try bytes.failure_expect("handle_render", short.slice(), .call_unreadable, said_short);

    var two: Bytes = .{};
    item_call(&two, "{}");
    two.raw(&.{1});
    two.rows(&item_columns, 2);
    try bytes.failure_expect("handle_render", two.slice(), .call_unreadable, "[prefetch] " ++
        ".get_item: `item`: 2 rows for a read of one");

    var sets: Bytes = .{};
    item_call(&sets, "{}");
    sets.raw(&.{2});
    try bytes.failure_expect("handle_render", sets.slice(), .call_unreadable, "[prefetch] " ++
        ".get_item: the server sent 2 row sets for the 1 reads of the prefetch");

    // A cell whose type tag is none.
    var tag: Bytes = .{};
    item_call(&tag, "{}");
    tag.raw(&.{1});
    tag.rows(&item_columns, 1);
    const at = tag.used;
    tag.raw(&.{99});
    var said: [200]u8 = undefined;
    try bytes.failure_expect("handle_render", tag.slice(), .call_unreadable, try std.fmt.bufPrint(
        &said,
        "[prefetch] .get_item: `item`: its rows cannot be read, at byte {d} of the CALL's args",
        .{at},
    ));
}

test "refused: a CALL that ends early says so, and not that its rows are too many" {
    defer adapter.memory.clear();

    // More rows allowed than there is memory for, and a CALL that says it
    // has them and holds one.
    const Prefetch = struct { names: []const struct { name: []const u8 } };
    const most = adapter.memory.arena_size;
    var call: Bytes = .{};
    call.raw(&.{1});
    call.rows(&.{"name"}, most);
    call.cell(.{ .text = "one" });
    var rows: adapter.Rows = .{ .bytes = call.slice(), .pos = 0 };
    var prefetched: Prefetch = undefined;
    rows.read_all(Prefetch, &.{most}, &prefetched);
    try testing.expectEqual(.call_unreadable, adapter.memory.refused().?.class.?);
}

test "refused: data that is not of the action's type" {
    for ([_]struct { []const u8, wire.FailureClass, []const u8 }{
        .{ "{\"pinned\":true}", .threw, "the route's data has no `name`, which Data has" },
        .{ "{\"name\":\"a\",\"colour\":1}", .threw, "the route's data has `colour`, " ++
            "and Data has no such field" },
        .{ "{\"name\":1}", .threw, "the route's data: `name` is not text" },
        .{ "{\"name\":\"a\",\"name\":\"b\"}", .threw, "the route's data: `name` is " ++
            "not there once" },
        .{ "{\"name\":\"a\",\"pinned\":0}", .threw, "the route's data: `pinned` is not true or " ++
            "false" },
        .{ "{\"name\":\"a\",\"parent\":\"b\"}", .threw, "the route's data: `parent` is not " ++
            "an id, 32 lowercase hex digits" },
        .{ "[]", .threw, "the route's data is not an object" },
        .{ "{\"name\":\"a\"", .call_unreadable, "the route's data is not JSON" },
        .{ "{} {}", .threw, "the route's data has no `name`, which Data has" },
        .{ "\xff", .call_unreadable, "the route's data is not JSON" },
    }) |case| {
        const data, const class, const words = case;
        var call: Bytes = .{};
        call.handle_render(0, add_note, 0, data);
        call.raw(&.{1});
        call.rows(&.{ "id", "name" }, 0);
        var said: [300]u8 = undefined;
        const text = try std.fmt.bufPrint(&said, "[route] .add_note: {s}", .{words});
        try bytes.failure_expect("handle_render", call.slice(), class, text);
    }
}

// =====================================================================
// What an action does, past what it may
// =====================================================================

/// What the actions below do wrong.
const Mistake = enum {
    none,
    message_of_another,
    param_unknown,
    id_empty,
    read_not_returned,
    read_returned_twice,
    read_made_by_hand,
    reads_too_large,
    status_not_read,
    signs_in_no_one,
    keeps_beside_ok,
    /// No mistakes: what a handle may answer.
    revokes,
    revokes_and_signs_in,
    refuses_and_keeps,
    writes_and_page_too_large,
    page_empty,
    random_id_unnamed,
    random_id_name_long,
    random_int_unnamed,
    random_int_of_none,
    random_int_large,
    random_bytes_unnamed,
    random_bytes_of_none,
    random_bytes_large,
};
var mistake: Mistake = .none;
/// The id the route below gives.
var id_given: ?[]const u8 = null;

const Row = struct { value: []const u8 };
const Pair = struct { account: ?Row, code: ?Row };
const PairStatus = enum { ok, code_unknown, signed_in_already };
const NoData = struct {};

const long_text = "a" ** wire.cell_value_max;

/// The app's own actions but for two, which do as `mistake` says.
const Mistaken = adapter.AdapterType(struct {
    pub const get_item = struct {
        pub fn route(_: t.RouteParams, _: []const u8) ?t.Message {
            if (mistake == .message_of_another) return t.Message.init(.add_note, null, NoData{});
            return t.Message.init(.get_item, null, NoData{});
        }
        pub const prefetch = app.get_item.prefetch;
        pub const handle = app.get_item.handle;
        pub const render = app.get_item.render;
    };
    pub const add_note = app.add_note;
    pub const list_notes = app.list_notes;
    pub const leap = app.leap;
    pub const sign_in = struct {
        const Context = t.HandlerContext(Pair, NoData, PairStatus);

        pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
            // What it gives back is passed over: the request fails already.
            if (mistake == .param_unknown and params.get("cod") == null) return null;
            if (mistake == .id_empty) return t.Message.init(.sign_in, "", NoData{});
            const given = id_given orelse return t.Message.init(.sign_in, null, NoData{});
            // In a buffer of the route's own, as text it decoded would be.
            var buffer: [128]u8 = undefined;
            const id = std.fmt.bufPrint(&buffer, "{s}", .{given}) catch unreachable;
            defer @memset(&buffer, 0xaa);

            return t.Message.init(.sign_in, id, NoData{});
        }

        pub fn prefetch(_: t.RequestContext(NoData), storage: *t.Storage) t.Queries(Pair) {
            const text: []const u8 = if (mistake == .reads_too_large) long_text else "";
            const one = storage.query(Row, "SELECT 1", .{text});
            if (mistake == .read_returned_twice) return .{ .account = one, .code = one };
            if (mistake == .read_made_by_hand) return .{ .account = one, .code = .{ .number = 7 } };
            const two = storage.query(Row, "SELECT 2", .{text});
            if (mistake == .read_not_returned) _ = storage.query(Row, "SELECT 3", .{});
            return .{ .account = one, .code = two };
        }

        pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
            draw(&ctx.random);
            if (mistake == .writes_and_page_too_large) {
                for (0..3) |_| db.execute("INSERT INTO a VALUES (?1)", .{long_text}, .{});
            }
            return switch (mistake) {
                .status_not_read => .{ .status = .not_found },
                .signs_in_no_one => .{ .status = .ok, .session = .{ .sign_in = 0 } },
                .keeps_beside_ok => .{ .status = .ok, .keep = true },
                .revokes => .{ .status = .ok, .session = .{ .revoke = bytes.id } },
                .revokes_and_signs_in => .{
                    .status = .ok,
                    .session = .{ .revoke_sign_in = bytes.id },
                },
                .refuses_and_keeps => .{ .status = .code_unknown, .keep = true },
                else => .{ .status = .ok },
            };
        }

        pub fn render(_: Context, page: *t.Page) void {
            if (mistake == .page_empty) return;
            page.html(if (mistake == .writes_and_page_too_large) long_text else "<p>", .{});
        }
    };
});

/// Draw from an operation's randomness what it does not have.
fn draw(random: *const adapter.context.Random) void {
    var token: [protocol.handler_random.bytes_max + 1]u8 = undefined;
    const name_long = "n" ** (protocol.handler_random.name_max + 1);
    switch (mistake) {
        .random_id_unnamed => assert(random.id("") != 0),
        .random_id_name_long => assert(random.id(name_long) != 0),
        .random_int_unnamed => _ = random.int("", 6),
        .random_int_of_none => _ = random.int("die", 0),
        .random_int_large => _ = random.int("die", (1 << 32) + 1),
        .random_bytes_unnamed => random.bytes("", token[0..32]),
        .random_bytes_of_none => random.bytes("token", token[0..0]),
        .random_bytes_large => random.bytes("token", &token),
        else => {},
    }
}

var mistaken_out: [wire.frame_max]u8 = undefined;

fn mistaken_expect(
    chosen: Mistake,
    call: []const u8,
    class: wire.FailureClass,
    words: []const u8,
) !void {
    mistake = chosen;
    defer mistake = .none;

    const failure = wire.parse_failure(try mistaken_answer(call, .failure)) orelse
        return error.TestNoFailure;
    try testing.expectEqualStrings(words, failure.text);
    try testing.expectEqual(class, failure.class);

    // The process answers the next CALL, as it would have.
    mistake = .none;
    const next = try mistaken_answer(call, .success);
    try testing.expectEqualSlices(u8, if (std.mem.eql(u8, call, "route_prefetch"))
        "\x00\x03" ++ "\x00" ** 16 ++ "\x00\x02{}\x02" ++
            "\x00\x00\x08SELECT 1\x01\x03\x00\x00" ++
            "\x00\x00\x08SELECT 2\x01\x03\x00\x00" ++
            "\x02\x07account\x00\x04code\x00"
    else
        "\x00\x02ok\x00\x00\x00\x00\x00\x01\x01\x00\x00\x00\x03<p>", next);
}

test "a handle revokes a user, and keeps a refusal's writes" {
    defer mistake = .none;

    const id = "\x10\x0f\x0e\x0d\x0c\x0b\x0a\x09\x08\x07\x06\x05\x04\x03\x02\x01";
    const rest = "\x00\x00\x00\x01\x01\x00\x00\x00\x03<p>";
    for ([_]struct { Mistake, []const u8 }{
        .{ .revokes, "\x00\x02ok\x03" ++ id ++ "\x00" ++ rest },
        .{ .revokes_and_signs_in, "\x00\x02ok\x04" ++ id ++ "\x00" ++ rest },
        .{ .refuses_and_keeps, "\x00\x0ccode_unknown\x00\x01" ++ rest },
    }) |case| {
        mistake, const expected = case;
        try testing.expectEqualSlices(
            u8,
            expected,
            try mistaken_answer("handle_render", .success),
        );
    }
}

/// The data of what the mistaken actions answer a CALL of `sign_in` with.
fn mistaken_answer(call: []const u8, flag: wire.ResultFlag) ![]const u8 {
    var args: Bytes = .{};
    if (std.mem.eql(u8, call, "route_prefetch")) {
        const item = mistake == .message_of_another;
        const path = if (item) "/items/" ++ bytes.id_text else "/sign-in";
        args.route_prefetch(0, if (item) 0 else 2, path, "");
    } else {
        args.handle_render(0, @intFromEnum(project.Operation.sign_in), 0, "{}");
        args.raw(&.{2});
        args.rows(&.{"value"}, 0);
        args.rows(&.{"value"}, 0);
    }
    const answer = Mistaken.answer(call, 1, args.slice(), &mistaken_out);
    try testing.expect(adapter.memory.untouched());
    const frame = wire.parse_sidecar_frame(answer) orelse return error.TestNoFrame;
    const result = wire.parse_result_payload(frame.payload) orelse return error.TestNoPayload;
    try testing.expectEqual(flag, result.flag);
    return result.data;
}

test "refused: what a phase returns" {
    // Without a mistake they answer.
    _ = try mistaken_answer("route_prefetch", .success);
    _ = try mistaken_answer("handle_render", .success);

    try mistaken_expect(.message_of_another, "route_prefetch", .threw, "[route] .get_item: it " ++
        "gave the action .add_note: a route's message is its own action's");
    try mistaken_expect(.param_unknown, "route_prefetch", .threw, "[route] .sign_in: " ++
        "params.get(\"cod\"): this path has no parameters; the action did not run. Write the " ++
        "name as the route's `// match` or `// query` has it");
    try mistaken_expect(.id_empty, "route_prefetch", .threw, "[route] .sign_in: it gives the " ++
        "id \"\": an id is 32 lowercase hex digits, and the action did not run. Give null if " ++
        "the action has none");
    try mistaken_expect(.read_not_returned, "route_prefetch", .threw, "[prefetch] .sign_in: it " ++
        "asks for a read it does not return: SELECT 3");
    try mistaken_expect(.read_returned_twice, "route_prefetch", .threw, "[prefetch] .sign_in: " ++
        "`account` and `code` are one read, returned twice: each field has a read of its own");
    try mistaken_expect(.read_made_by_hand, "route_prefetch", .threw, "[prefetch] .sign_in: " ++
        "`code` is no read this prefetch asked for: it is what storage.query or " ++
        "storage.query_all gives");
    try mistaken_expect(.reads_too_large, "route_prefetch", .limit, "[prefetch] .sign_in: its " ++
        "reads, with their SQL and parameters, are 131117 bytes; the most is 131072 " ++
        "(declarations_max)");
    try mistaken_expect(.signs_in_no_one, "handle_render", .threw, "[handle] .sign_in: its " ++
        "session names the user zero, which is no id");
    try mistaken_expect(.keeps_beside_ok, "handle_render", .threw, "[handle] .sign_in: keep = " ++
        "true beside .ok; the writes of .ok are kept anyway");
    try mistaken_expect(.page_empty, "handle_render", .threw, "[render] .sign_in: the render " ++
        "wrote nothing on page; every branch of a render writes its answer: " ++
        "page.html(markup, .{}), page.sig(values) or page.run(code, values)");
    try mistaken_expect(.writes_and_page_too_large, "handle_render", .limit, "[render] " ++
        ".sign_in: the answer, its writes and its page together, is more than the " ++
        "262144 bytes a frame holds (frame_max)");
}

test "a route parameter: a value, none in this request, and a name the route does not have" {
    var given: protocol.parse.RouteParams = .{};
    for ([_][2][]const u8{ .{ "id", "7" }, .{ "before", "b" } }, 0..) |param, index| {
        given.keys[index], given.values[index] = param;
        given.len += 1;
    }
    const params: t.RouteParams = .{ .given = given, .query_names = &.{ "before", "after" } };
    try testing.expectEqualStrings("7", params.get("id").?);
    try testing.expectEqualStrings("b", params.get("before").?);
    try testing.expectEqual(null, params.get("after"));
    try testing.expectEqual(null, adapter.memory.refused());

    const long = "\u{e9}" ** 100;
    for ([_][2][]const u8{
        .{ "idd", "idd" },      .{ "", "" }, .{ "Id", "Id" }, .{ "a\xff", "a\u{fffd}" },
        .{ long, long[0..64] },
    }) |case| {
        const name, const shown = case;
        try testing.expectEqual(null, params.get(name));
        var words: [400]u8 = undefined;
        try refused_expect(.threw, try std.fmt.bufPrint(&words, "params.get(\"{s}\"): this " ++
            "path's parameters are `id`, `before`, `after`; the action did not run. Write the " ++
            "name as the route's `// match` or `// query` has it", .{shown}));
    }
}

test "an id that is none turns the request away, and is told, cut on a character" {
    defer id_given = null;

    const digits = bytes.id_text;
    // As `runRoute` answers each (packages/ts/src/route_request.ts), and
    // most of them are those of its tests.
    for ([_][2][]const u8{
        .{ "7", "7" },
        .{ "-", "-" },
        .{ "a" ** 31, "a" ** 31 },
        .{ "a" ** 33, "a" ** 33 },
        .{ "A" ** 32, "A" ** 32 },
        .{ "a" ** 15 ++ "_" ++ "a" ** 16, "a" ** 15 ++ "_" ++ "a" ** 16 },
        .{ "+" ++ "a" ** 31, "+" ++ "a" ** 31 },
        .{ "-0x" ++ "a" ** 29, "-0x" ++ "a" ** 29 },
        .{ "a" ** 31 ++ "g", "a" ** 31 ++ "g" },
        .{ digits ++ " ", digits ++ " " },
        .{ "0" ** 32, "0" ** 32 },
        .{ "0" ** 8 ++ "-" ++ "0" ** 24, "0" ** 8 ++ "-" ++ "0" ** 24 },
        .{ "a" ** 100, "a" ** 64 },
        .{ "a" ** 63 ++ "\u{e9}", "a" ** 63 },
        .{ "a" ** 62 ++ "\u{e9}b", "a" ** 62 ++ "\u{e9}" },
        .{ "a" ** 61 ++ "\u{1f600}b", "a" ** 61 },
        // No text at all: told as text all the same.
        .{ "\xff", "\u{fffd}" },
        .{ "\x80" ** 100, "\u{fffd}" ** 21 },
    }) |case| {
        const given, const told = case;
        errdefer std.debug.print("the id: {s}\n", .{given});
        id_given = given;
        const declined = wire.parse_route_declined(
            try mistaken_answer("route_prefetch", .route_declined),
        ) orelse return error.TestNone;
        try testing.expectEqual(wire.RouteDecline.id_malformed, declined.decline);
        try testing.expectEqual(@intFromEnum(project.Operation.sign_in), declined.operation);
        try testing.expectEqualStrings(told, declined.text);
    }
    // One that is an id, whatever dashes are in it.
    for ([_][]const u8{
        digits, "01020304-0506-0708-090a-0b0c0d0e0f10", "-" ++ digits ++ "--",
    }) |given| {
        id_given = given;
        const data = try mistaken_answer("route_prefetch", .success);
        try testing.expectEqual(bytes.id, std.mem.readInt(u128, data[2..18], .little));
    }
}

test "an id that is none turns a request of one trip away too" {
    id_given = "B3";
    defer id_given = null;

    var args: Bytes = .{};
    const sign_in = @intFromEnum(project.Operation.sign_in);
    args.one_trip(0, sign_in, 2, "/sign-in", "", "");
    args.raw(&.{0});
    const frame = Mistaken.answer("handle_render", 1, args.slice(), &mistaken_out);
    try testing.expect(adapter.memory.untouched());
    const payload = wire.parse_sidecar_frame(frame).?.payload;
    const result = wire.parse_result_payload(payload) orelse return error.TestNoPayload;
    try testing.expectEqual(wire.ResultFlag.route_declined, result.flag);
    const declined = wire.parse_route_declined(result.data) orelse return error.TestNone;
    try testing.expectEqual(wire.RouteDecline.id_malformed, declined.decline);
    try testing.expectEqualStrings("B3", declined.text);
}

test "refused: what an action asks of its randomness, past what there is" {
    const name = "ctx.random.{s}: the name is {d} bytes; it is 1 to 64 (name_max)";
    const large = "ctx.random.bytes: {d} bytes are asked for; one name gives 1 to 256 (bytes_max)";
    const bound = "ctx.random.int: its bound is {d}; it is 1 to 4294967296 (int_bound_max)";
    inline for (.{
        .{ .random_id_unnamed, name, .{ "id", 0 } },
        .{ .random_id_name_long, name, .{ "id", 65 } },
        .{ .random_int_unnamed, name, .{ "int", 0 } },
        .{ .random_int_of_none, bound, .{0} },
        .{ .random_int_large, bound, .{4294967297} },
        .{ .random_bytes_unnamed, name, .{ "bytes", 0 } },
        .{ .random_bytes_of_none, large, .{0} },
        .{ .random_bytes_large, large, .{257} },
    }) |case| {
        const chosen, const format, const values = case;
        const words = std.fmt.comptimePrint("[handle] .sign_in: " ++ format, values);
        try mistaken_expect(chosen, "handle_render", .limit, words);
    }
}

test "refused: any CALL with some of its bytes others, and the next is answered" {
    var prng = stdx.PRNG.from_seed(testing.random_seed);
    var refusals: u32 = 0;
    const rounds = 20_000;
    for (0..rounds) |_| {
        var call: Bytes = .{};
        const name = call_any(&call, prng.int_inclusive(u8, 5));
        for (0..prng.range_inclusive(u8, 1, 6)) |_| {
            // After the context half the time, where most is read.
            const least: usize = if (prng.boolean()) wire.operation_context_size else 0;
            const at = prng.range_inclusive(usize, least, call.used - 1);
            call.buffer[at] = switch (prng.int_inclusive(u8, 3)) {
                0 => 0,
                1 => 0xff,
                2 => call.buffer[at] +% 1,
                else => prng.int(u8),
            };
        }
        // `answer` holds the RESULT to its form and the memory to zeros.
        const result = try bytes.answer(name, call.slice());
        if (result.flag != .failure) continue;
        refusals += 1;
        const failure = wire.parse_failure(result.data) orelse return error.TestNoFailure;
        try testing.expect(failure.text.len > 0);
    }
    // Both happened, often: the changes reach past the first check.
    try testing.expect(refusals > rounds / 4);
    try testing.expect(refusals < rounds * 9 / 10);
    for (0..6) |kind| {
        var call: Bytes = .{};
        const name = call_any(&call, @intCast(kind));
        const result = try bytes.answer(name, call.slice());
        try testing.expectEqual(wire.ResultFlag.success, result.flag);
    }
}

/// A CALL each of the app's actions answers.
fn call_any(call: *Bytes, kind: u8) []const u8 {
    switch (kind) {
        0 => call.route_prefetch(0, 0, "/items/" ++ bytes.id_text, ""),
        1 => call.route_prefetch(0, 2, "/notes?pinned=%C3%A9", "{\"name\":\"a \\u00e9 b\"}"),
        2 => {
            item_call(call, "{}");
            item_row(call);
        },
        3 => {
            call.handle_render(0, add_note, 0, "{\"name\":\"\\n\",\"pinned\":true,\"parent\":\"" ++
                bytes.id_text ++ "\"}");
            call.raw(&.{1});
            call.rows(&.{ "id", "name" }, 2);
            for (0..2) |_| {
                call.cell(.{ .text = bytes.id_text });
                call.cell(.{ .text = "one" });
            }
        },
        4 => {
            const sign_in = @intFromEnum(project.Operation.sign_in);
            call.handle_render(bytes.user, sign_in, 0, "{\"code\":\"123456\"}");
            call.raw(&.{2});
            call.rows(&.{"email"}, 0);
            call.rows(&.{ "user_id", "sent_at" }, 1);
            call.cell(.{ .text = bytes.id_text });
            call.cell(.{ .integer = -5 });
        },
        5 => one_trip_call(call),
        else => unreachable,
    }
    return if (kind < 2) "route_prefetch" else "handle_render";
}

/// A request of one trip for `get_item`, its parameters what its read
/// binds.
fn one_trip_call(call: *Bytes) void {
    const params = [_]u8{ 1, 1, 3, 0, 32 } ++ bytes.id_text;
    call.one_trip(0, get_item, 0, "/items/" ++ bytes.id_text, params, "");
    item_row(call);
}

test "a status the build did not read is sent alone, for the server to refuse" {
    mistake = .status_not_read;
    defer mistake = .none;

    var reader: bytes.Reader = .{ .bytes = try mistaken_answer("handle_render", .success) };
    try bytes.said_expect(&reader, .{ .status = "not_found" });
    try bytes.pieces_expect(&reader, &.{});
}

/// Hold what was just refused to its words, and forget it.
fn refused_expect(class: wire.FailureClass, words: []const u8) !void {
    const refusal = adapter.memory.refused() orelse return error.TestNotRefused;
    try testing.expectEqualStrings(words, refusal.text());
    try testing.expectEqual(class, refusal.class.?);
    adapter.memory.clear();
}

fn parameter_expect(value: anytype, class: wire.FailureClass, words: []const u8) !void {
    var db: t.Db = .{};
    db.execute("DELETE FROM a WHERE b = ?2", .{ 1, value }, .{ .rows = .any });
    try testing.expectEqual(0, db.count);
    var said: [300]u8 = undefined;
    try refused_expect(class, try std.fmt.bufPrint(&said, "db.execute: parameter 2 is {s}. The " ++
        "statement: DELETE FROM a WHERE b = ?2", .{words}));
}

test "refused: a parameter that cannot be bound" {
    try parameter_expect(@as(u64, 1 << 63), .limit, "9223372036854775808, past the greatest " ++
        "whole number SQLite holds");
    try parameter_expect(std.math.nan(f64), .threw, "NaN, which SQLite would store as NULL: " ++
        "give null if that is meant");
    try parameter_expect("\xff", .threw, "text that is not UTF-8: bytes are given as " ++
        "`t.Blob{ .bytes = ... }`");
    try parameter_expect(long_text ++ "a", .limit, "65536 bytes; the most is 65535 " ++
        "(cell_value_max)");

    // At the limits it is bound.
    var db: t.Db = .{};
    db.execute("X", .{ long_text, @as(u64, (1 << 63) - 1), std.math.inf(f64), t.Blob{
        .bytes = "\xff",
    } }, .{});
    try testing.expectEqual(null, adapter.memory.refused());
    try testing.expectEqual(1, db.count);
    adapter.memory.clear();
}

test "refused: SQL that is empty or too long, and one statement too many" {
    const longest = "X" ** wire.sql_max;
    var db: t.Db = .{};
    db.execute(longest, .{}, .{});
    try testing.expectEqual(1, db.count);
    db.execute("", .{}, .{});
    try refused_expect(.limit, "db.execute: the SQL is 0 bytes; it is 1 to 4096 (sql_max)");
    db.execute(longest ++ "X", .{}, .{});
    try refused_expect(.limit, "db.execute: the SQL is 4097 bytes; it is 1 to 4096 (sql_max)");

    var writes: t.Db = .{};
    for (0..wire.writes_max) |_| writes.execute("X", .{}, .{});
    try testing.expectEqual(null, adapter.memory.refused());
    writes.execute("X", .{}, .{});
    try refused_expect(.limit, "db.execute: a handle makes at most 21 writes (writes_max)");

    var reads: t.Storage = .{};
    for (0..wire.queries_max) |index| {
        try testing.expectEqual(index, reads.query(Row, "X", .{}).number);
    }
    _ = reads.query_all(Row, 5, "X", .{});
    try refused_expect(.limit, "storage.query_all: a prefetch makes at most 16 reads " ++
        "(queries_max)");

    var large: t.Db = .{};
    for (0..4) |_| large.execute("X", .{long_text}, .{});
    try testing.expectEqual(3, large.count);
    try refused_expect(.limit, "db.execute: the statements of one request, with their " ++
        "parameters, are more than the 262144 bytes an answer holds (frame_max)");
}

test "refused: more rows than a write can say it changes" {
    var db: t.Db = .{};
    const most: u64 = std.math.maxInt(u32);
    db.execute("X", .{}, .{ .rows = most });
    try testing.expectEqual(1, db.count);
    for ([_]i64{ -1, 1 << 32 }) |rows| {
        db.execute("X", .{}, .{ .rows = rows });
        try testing.expectEqual(1, db.count);
        var said: [120]u8 = undefined;
        try refused_expect(.limit, try std.fmt.bufPrint(&said, "db.execute: it says it changes " ++
            "{d} rows; a write says 0 to 4294967295, or .any", .{rows}));
    }
}

test "refused: the first reason is the one said" {
    var db: t.Db = .{};
    db.execute("", .{}, .{});
    db.execute("X", .{std.math.nan(f64)}, .{});
    var page: t.Page = .{};
    page.html("\xff", .{});
    try refused_expect(.limit, "db.execute: the SQL is 0 bytes; it is 1 to 4096 (sql_max)");
}

test "refused: markup and selectors the server would not take" {
    const document = " <!DOCTYPE html><p>";
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ document, "#a", "page.html: a whole document is not placed: `page.html(document, " ++
            ".{})` is the page" },
        .{ "\xff", "#a", "page.html: the markup is not UTF-8" },
        .{ "a\x07", "#a", "page.html: the markup holds the control character 0x07 at 1; only a " ++
            "tab, a line feed and a carriage return may be in it" },
        .{ "a", "", "page.html: the selector is empty; it names the one element to change" },
        .{ "a", "\xff", "page.html: the selector is not UTF-8" },
        .{ "a", "#a\n", "page.html: the selector holds the control character 0x0a at 2; it " ++
            "holds none" },
    }) |case| {
        const markup, const selector, const words = case;
        var page: t.Page = .{};
        page.html(markup, .{ .append = selector });
        try testing.expectEqual(0, page.count);
        try refused_expect(.threw, words);
    }
    for ([_][2][]const u8{ .{ document, "<p>" }, .{ "<p>", document } }) |both| {
        var page: t.Page = .{};
        for (both) |markup| page.html(markup, .{});
        try refused_expect(.threw, "page.html: a whole document is the only markup of its page, " ++
            "and this page has other markup");
    }
    var page: t.Page = .{};
    page.remove("a" ** wire.selector_max);
    try testing.expectEqual(1, page.count);
    page.remove("a" ** (wire.selector_max + 1));
    try refused_expect(.limit, "page.remove: the selector is 257 bytes; the most is 256 " ++
        "(selector_max)");
}

test "refused: a page that is too long, or of too many pieces" {
    const half = "a" ** (protocol.page_max / 2);
    var page: t.Page = .{};
    page.html(half, .{});
    page.html(half, .{ .append = "#a" });
    try testing.expectEqual(null, adapter.memory.refused());
    page.html("a", .{});
    try refused_expect(.limit, std.fmt.comptimePrint("page.html: the page's markup would be " ++
        "{d} bytes; the most a response carries is {d} (page_max)", .{
        protocol.page_max + 1, protocol.page_max,
    }));

    var pieces: t.Page = .{};
    for (0..wire.items_max) |_| pieces.sig(.{ .count = 1 });
    try testing.expectEqual(null, adapter.memory.refused());
    pieces.run("f()", .{});
    try refused_expect(.limit, "page.run: a render writes at most 16 pieces (items_max)");
}

test "refused: values the browser would read as others" {
    var page: t.Page = .{};
    page.sig(.{ .count = @as(i64, 1 << 53) });
    try refused_expect(.limit, "page.sig's values: `count` is 9007199254740992, a whole number " ++
        "past 2^53, where JavaScript rounds: give it as text");
    page = .{};
    page.sig(.{ .count = std.math.inf(f64) });
    try refused_expect(.threw, "page.sig's values: `count` is inf, which JSON has no way to say");
    page = .{};
    page.run("f(name)", .{ .name = @as([]const u8, "\xff") });
    try refused_expect(.threw, "page.run's values: `name` is text that is not UTF-8");
    page = .{};
    page.run("f(id)", .{ .id = @as(u128, 0) });
    try refused_expect(.threw, "page.run's values: `id` is an id of zero, which is no id: make " ++
        "the field optional and give null");
    page = .{};
    page.sig(.{ .count = 1, .id = @as(?u128, null) });
    try testing.expectEqual(0, page.count);
    try refused_expect(.threw, "page.sig's values: `id` is null; a signal is a bool, a number, " ++
        "text or an id");
}

test "an id in a signal is its digits as text, and a number is a number" {
    defer adapter.memory.clear();

    var page: t.Page = .{};
    page.sig(.{
        .given = @as(?u128, bytes.id),
        .drawn = @as(u128, 0xbeef),
        .count = @as(u64, 0xbeef),
        .written = 48879,
    });
    try testing.expectEqual(null, adapter.memory.refused());
    try testing.expectEqualStrings("{\"given\":\"" ++ bytes.id_text ++ "\",\"drawn\":" ++
        "\"0000000000000000000000000000beef\",\"count\":48879,\"written\":48879}", adapter.memory
        .page[wire.item_header_size..adapter.memory.page_used]);
}

/// An object in an object, `count` of them.
fn NestedType(comptime count: u8) type {
    if (count == 1) return struct {};
    return struct { a: NestedType(count - 1) = .{} };
}

test "refused: data past its depth and its length" {
    const depth_max = adapter.json.depth_max;
    // As deep as it may be: written, and read back.
    const deepest = t.Message.init(.get_item, null, NestedType(depth_max){});
    try testing.expectEqual(null, adapter.memory.refused());
    _ = try adapter.json.read(NestedType(depth_max), deepest.data, "it");
    adapter.memory.clear();

    _ = t.Message.init(.get_item, null, NestedType(depth_max + 1){});
    try refused_expect(.threw, "the route's data (body_max): `a` nests deeper than 16 levels");
    const deeper = "{\"a\":" ** depth_max ++ "{}" ++ "}" ** depth_max;
    const read = adapter.json.read(NestedType(depth_max + 1), deeper, "it");
    try testing.expectError(error.Refused, read);
    try refused_expect(.threw, "it: `a` nests deeper than 16 levels");

    // Its quotes and its name are 8 bytes of it.
    const text = "a" ** 4096;
    const longest = t.Message.init(.get_item, null, .{ .a = text[0 .. text.len - 8] });
    try testing.expectEqual(null, adapter.memory.refused());
    try testing.expectEqual(4096, longest.data.len);
    adapter.memory.clear();
    _ = t.Message.init(.get_item, null, .{ .a = text[0 .. text.len - 7] });
    try refused_expect(.limit, "the route's data (body_max): it is more than 4096 bytes of JSON");
}

test "refused: a CALL whose values do not fit the memory there is" {
    const words = std.fmt.comptimePrint("the values of one request are more than the {d} bytes " ++
        "there are for them (arena_size)", .{adapter.memory.arena_size});
    const values = adapter.memory.allocator();
    // Aligned as it is asked for, past the arena's own alignment too.
    _ = try values.alloc(u8, 1);
    const aligned = try values.alignedAlloc(u8, 4096, 8);
    try testing.expect(std.mem.isAligned(@intFromPtr(aligned.ptr), 4096));
    adapter.memory.clear();
    try testing.expectError(error.OutOfMemory, values.alloc(u8, adapter.memory.arena_size + 1));
    _ = try values.alloc(u8, adapter.memory.arena_size);
    try testing.expectError(error.OutOfMemory, values.alloc(u8, 1));
    _ = t.Message.init(.get_item, null, NoData{});
    try refused_expect(.limit, words);
}

test "refused: words over their length are cut on a character" {
    adapter.memory.refuse(.threw, "{s}", .{"é" ** wire.failure_text_max});
    const text = adapter.memory.refused().?.text();
    try testing.expectEqual(wire.failure_text_max / 2 * 2, text.len);
    try testing.expect(std.unicode.utf8ValidateSlice(text));
    adapter.memory.clear();
}
