//! Each CALL the adapter answers, over the test app: every field of the
//! answer read back with the server's readers.

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");
const adapter = @import("adapter");
const t = @import("kissly");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;
const Reader = bytes.Reader;

const wire = protocol.wire;

const visitor_text = "212223242526272829" ++ "2a2b2c2d2e2f30";

/// The random id a CALL's seed gives a name, as the app draws it.
fn random_text(name: []const u8) [32]u8 {
    const random: protocol.handler_random.HandlerRandom = .{ .seed = bytes.seed };
    var text: [32]u8 = undefined;
    _ = std.fmt.bufPrint(&text, "{x:0>32}", .{random.id(name)}) catch unreachable;
    return text;
}

test "route_prefetch: a read by its id: the action, the id, its data and one read" {
    var call: Bytes = .{};
    call.route_prefetch(0, 0, "/items/" ++ bytes.id_text, "");
    const result = try bytes.answer("route_prefetch", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqual(@intFromEnum(project.Operation.get_item), reader.int(u16, .big));
    try testing.expectEqual(bytes.id, reader.int(u128, .little));
    try testing.expectEqualStrings("{}", reader.sized());
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query), reader.int(u8, .big));
    try reader.statement_expect(
        "SELECT name, price_cents, weight, sold_out FROM items WHERE id = ?1",
        &.{.{ .text = bytes.id_text }},
    );
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqualStrings("item", reader.take(reader.int(u8, .big)));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query), reader.int(u8, .big));
    try reader.end_expect();
}

test "route_prefetch: data from a body and a query; a list; no id" {
    var call: Bytes = .{};
    // The other parameter is not ASCII: the query is read all the same.
    const path = "/notes?other=\xc3\xa9\xff&pinned=yes";
    call.route_prefetch(0, 2, path, "{\"name\":\"a \\\"b\\\" \xc3\xa9\"}");
    const result = try bytes.answer("route_prefetch", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqual(@intFromEnum(project.Operation.add_note), reader.int(u16, .big));
    try testing.expectEqual(0, reader.int(u128, .little));
    try testing.expectEqualStrings(
        "{\"name\":\"a \\\"b\\\" \xc3\xa9\",\"pinned\":true,\"parent\":null}",
        reader.sized(),
    );
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query_all), reader.int(u8, .big));
    try reader.statement_expect(
        "SELECT id, name FROM notes WHERE visitor = ?1 ORDER BY added_at LIMIT ?2",
        &.{ .{ .text = visitor_text }, .{ .integer = 4 } },
    );
    try testing.expectEqual(1, reader.int(u8, .big));
    try testing.expectEqualStrings("notes", reader.take(reader.int(u8, .big)));
    try testing.expectEqual(@intFromEnum(wire.QueryMode.query_all), reader.int(u8, .big));
    try reader.end_expect();
}

test "route_prefetch: who asks and the time are bound; nobody is NULL" {
    for ([_]u128{ 0, bytes.user }) |user| {
        var call: Bytes = .{};
        call.route_prefetch(user, 2, "/sign-in", "{\"code\":\"123456\"}");
        const result = try bytes.answer("route_prefetch", call.slice());
        try testing.expectEqual(wire.ResultFlag.success, result.flag);

        var reader: Reader = .{ .bytes = result.data };
        _ = reader.take(2 + 16);
        try testing.expectEqualStrings("{\"code\":\"123456\"}", reader.sized());
        try testing.expectEqual(2, reader.int(u8, .big));
        _ = reader.take(1);
        try reader.statement_expect("SELECT email FROM users WHERE id = ?1", &.{
            if (user == 0) .null else .{ .text = "0000000000000000000000000000beef" },
        });
        _ = reader.take(1);
        try reader.statement_expect(
            "SELECT user_id, sent_at FROM codes WHERE code = ?1 AND sent_at > ?2",
            &.{
                .{ .text = "123456" },
                .{ .integer = bytes.now_us / 1000 - 10 * 60 * 1000 },
            },
        );
        // The keys, in the order of the fields.
        try testing.expectEqual(2, reader.int(u8, .big));
        for ([_][]const u8{ "account", "code" }) |key| {
            try testing.expectEqualStrings(key, reader.take(reader.int(u8, .big)));
            try testing.expectEqual(@intFromEnum(wire.QueryMode.query), reader.int(u8, .big));
        }
        try reader.end_expect();
    }
}

test "route_prefetch: a route that gives null, and an address of no route" {
    const cases = [_]struct { u8, []const u8, []const u8, wire.RouteDeclined }{
        // Its body has no name.
        .{ 2, "/notes", "{}", .{
            .decline = .returned_null,
            .operation = @intFromEnum(project.Operation.add_note),
        } },
        .{ 2, "/nothing", "", .{ .decline = .no_match, .operation = 0 } },
        // The address of one, by another method.
        .{ 0, "/sign-in", "", .{ .decline = .no_match, .operation = 0 } },
        // An id that is none does not match its route.
        .{ 0, "/items/B3", "", .{ .decline = .no_match, .operation = 0 } },
    };
    for (cases) |case| {
        const method, const path, const body, const expected = case;
        var call: Bytes = .{};
        call.route_prefetch(0, method, path, body);
        const result = try bytes.answer("route_prefetch", call.slice());
        try testing.expectEqual(wire.ResultFlag.route_declined, result.flag);
        const declined = wire.parse_route_declined(result.data) orelse return error.TestNone;
        try testing.expectEqual(expected.decline, declined.decline);
        try testing.expectEqual(expected.operation, declined.operation);
        try testing.expectEqualStrings("", declined.text);
    }
}

test "route_prefetch: a request that is not UTF-8 is read with U+FFFD in its place" {
    var call: Bytes = .{};
    call.route_prefetch(0, 2, "/notes", "{\"name\":\"a\xff\xc3\"}");
    const result = try bytes.answer("route_prefetch", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    var reader: Reader = .{ .bytes = result.data };
    _ = reader.take(2 + 16);
    try testing.expectEqualStrings(
        "{\"name\":\"a\u{fffd}\u{fffd}\",\"pinned\":false,\"parent\":null}",
        reader.sized(),
    );
}

const item_columns = [_][]const u8{ "name", "price_cents", "weight", "sold_out" };

test "handle_render: a row read by its columns' names, in any order; markup returned" {
    const cases = [_]struct { i64, []const u8 }{
        .{ 0, "<p>For sale</p>" },
        .{ 1, "<p>Sold out</p>" },
    };
    for (cases) |case| {
        const sold_out, const markup = case;
        var call: Bytes = .{};
        call.handle_render(0, @intFromEnum(project.Operation.get_item), bytes.id, "{}");
        call.raw(&.{1});
        call.rows(&.{ "sold_out", "weight", "name", "price_cents" }, 1);
        call.cell(.{ .integer = sold_out });
        call.cell(.null);
        call.cell(.{ .text = "Mug \u{2615}" });
        call.cell(.{ .integer = 1250 });
        const result = try bytes.answer("handle_render", call.slice());
        try testing.expectEqual(wire.ResultFlag.success, result.flag);

        var reader: Reader = .{ .bytes = result.data };
        try bytes.said_expect(&reader, .{ .status = "ok" });
        try bytes.pieces_expect(&reader, &.{.{ .html, markup }});
    }
}

test "handle_render: no row is null, and the status is the handle's" {
    var call: Bytes = .{};
    // No body is no data: `{}`.
    call.handle_render(0, @intFromEnum(project.Operation.get_item), bytes.id, "");
    call.raw(&.{1});
    call.rows(&item_columns, 0);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    var reader: Reader = .{ .bytes = result.data };
    try bytes.said_expect(&reader, .{ .status = "not_found" });
    try bytes.pieces_expect(&reader, &.{.{ .html, "<p>That item is not there.</p>" }});
}

/// The args of `add_note` with `count` notes there already.
fn note_call(call: *Bytes, name: []const u8, count: u32) !void {
    var body: [4096]u8 = undefined;
    call.handle_render(0, @intFromEnum(project.Operation.add_note), 0, try std.fmt.bufPrint(
        &body,
        "{{\"name\":\"{s}\",\"pinned\":true,\"parent\":null}}",
        .{name},
    ));
    call.raw(&.{1});
    call.rows(&.{ "id", "name" }, count);
    for (0..count) |_| {
        call.cell(.{ .text = bytes.id_text });
        call.cell(.{ .text = "one" });
    }
}

test "handle_render: a write, its random id of the CALL's seed, and a page of two pieces" {
    var call: Bytes = .{};
    try note_call(&call, "A <b>", 2);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try bytes.said_expect(&reader, .{ .status = "ok", .writes = 1 });
    const note_id = random_text("note");
    try reader.statement_expect(
        "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        &.{
            .{ .text = &note_id },
            .{ .text = visitor_text },
            .{ .text = "A <b>" },
            .{ .integer = 1 },
            .null,
            .{ .integer = bytes.now_us / 1000 },
        },
    );
    try bytes.pieces_expect(&reader, &.{
        .{ .append, "#notes\n<li>New</li>" },
        .{ .signals, "{\"message\":\"A \\u003cb>\",\"kept\":3}" },
    });
}

/// The args of `list_notes`, with notes of these names.
pub fn list_call(call: *Bytes, names: []const []const u8) void {
    call.handle_render(0, @intFromEnum(project.Operation.list_notes), 0, "{}");
    call.raw(&.{1});
    call.rows(&.{"name"}, @intCast(names.len));
    for (names) |name| call.cell(.{ .text = name });
}

test "a name with a character no page may hold is cleaned, and the list still opens" {
    var route: Bytes = .{};
    route.route_prefetch(0, 2, "/notes", "{\"name\":\"a\\u007fb\\u0007c\"}");
    const routed = try bytes.answer("route_prefetch", route.slice());
    var reader: Reader = .{ .bytes = routed.data };
    _ = reader.take(2 + 16);
    const name = "a b c";
    try testing.expectEqualStrings(
        "{\"name\":\"" ++ name ++ "\",\"pinned\":false,\"parent\":null}",
        reader.sized(),
    );
    var list: Bytes = .{};
    list_call(&list, &.{name});
    const listed = try bytes.answer("handle_render", list.slice());
    try testing.expectEqual(wire.ResultFlag.success, listed.flag);
    try testing.expect(std.mem.indexOf(u8, listed.data, "<li>a b c</li>") != null);
}

test "handle_render: a page of the most markup there may be, from two buffers of that size" {
    const before = "<!DOCTYPE html><title>Notes</title><ul>";
    const around = before.len + "</ul>".len + 2 * "<li></li>".len;
    const long = "n" ** wire.cell_value_max;
    for ([_]usize{ 0, 1 }) |over| {
        var call: Bytes = .{};
        const rest = protocol.page_max - around - long.len + over;
        list_call(&call, &.{ long, long[0..rest] });
        const result = try bytes.answer("handle_render", call.slice());
        try testing.expectEqual(wire.ResultFlag.success, result.flag);
        var reader: Reader = .{ .bytes = result.data };
        try bytes.said_expect(&reader, .{ .status = "ok" });
        if (over == 0) {
            _ = reader.take(4);
            const markup = reader.take(reader.int(u32, .big));
            try testing.expectEqual(protocol.page_max, markup.len);
            try testing.expect(std.mem.startsWith(u8, markup, before ++ "<li>nnn"));
            try testing.expect(std.mem.endsWith(u8, markup, "nnn</li></ul>"));
        } else {
            const words = "<p>The notes do not fit a page.</p>";
            try bytes.pieces_expect(&reader, &.{.{ .html, words }});
        }
    }
}

test "a list with no row is a slice of none, and one of the most rows is whole" {
    for ([_]u32{ 0, 1, 100 }) |count| {
        var names: [100][]const u8 = @splat("a");
        names[99] = "z";
        var call: Bytes = .{};
        list_call(&call, names[100 - count ..]);
        const result = try bytes.answer("handle_render", call.slice());
        try testing.expectEqual(wire.ResultFlag.success, result.flag);
        const markup = "<!DOCTYPE html><title>Notes</title><ul>" ++ "<li>a</li>" ** 99 ++
            "<li>z</li></ul>";
        const shown = if (count == 0) "<ul></ul>" else markup[markup.len - 5 - 10 * count ..];
        try testing.expect(std.mem.endsWith(u8, result.data, shown));
        try testing.expectEqual(count, std.mem.count(u8, result.data, "<li>"));
    }
}

test "a write says its rows: none said, a count, or any" {
    defer adapter.memory.clear();

    var db: t.Db = .{};
    db.execute("INSERT INTO a VALUES (1)", .{}, .{});
    db.execute("DELETE FROM a", .{}, .{ .rows = 0 });
    db.execute("DELETE FROM a", .{}, .{ .rows = 4_294_967_295 });
    const counted: u8 = 7;
    db.execute("DELETE FROM a", .{}, .{ .rows = counted });
    db.execute("DELETE FROM a", .{}, .{ .rows = .any });
    try testing.expectEqual(null, adapter.memory.refused());

    var writes: [5]adapter.encode.Write = undefined;
    for (db.writes[0..db.count], &writes) |write, *each| {
        each.* = .{ .statement = write.statement.bytes(), .rows = write.rows };
    }
    var buffer: [wire.frame_max]u8 = undefined;
    var frame: adapter.encode.Frame = .{ .buffer = &buffer };
    adapter.encode.handle_answer(&frame, .{ .status = "ok", .writes = &writes });
    var reader: Reader = .{ .bytes = buffer[0..frame.used] };
    try testing.expectEqualStrings("ok", reader.sized());
    // The session, `keep`, and the number of writes; then each one's rows.
    try testing.expectEqualSlices(u8, &.{ 0, 0, 5 }, reader.take(3));
    for ([_]struct { wire.RowsKind, u32 }{
        .{ .unstated, 0 }, .{ .exactly, 0 }, .{ .exactly, 4_294_967_295 }, .{ .exactly, 7 },
        .{ .any, 0 },
    }) |rows| {
        const kind, const count = rows;
        try testing.expectEqual(@intFromEnum(kind), reader.int(u8, .big));
        try testing.expectEqual(count, reader.int(u32, .big));
    }
    try reader.statement_expect("INSERT INTO a VALUES (1)", &.{});
}

test "no id is null, and is bound as NULL" {
    var call: Bytes = .{};
    call.handle_render(0, @intFromEnum(project.Operation.get_item), 0, "{}");
    call.raw(&.{1});
    call.rows(&item_columns, 0);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    defer adapter.memory.clear();

    var db: t.Db = .{};
    const none: ?u128 = null;
    db.execute("X", .{ none, @as(?u128, bytes.id) }, .{});
    var reader: Reader = .{ .bytes = db.writes[0].statement.bytes() };
    try reader.statement_expect("X", &.{ .null, .{ .text = bytes.id_text } });
    try reader.end_expect();
}

test "handle_render: a refusal writes nothing" {
    const cases = [_]struct { []const u8, u32, []const u8, []const u8 }{
        .{ "", 0, "name_missing", "{\"message\":\"A note needs a name.\"}" },
        .{ "x", 3, "too_many", "{\"message\":\"There is no room for another note.\"}" },
    };
    for (cases) |case| {
        const name, const count, const status, const signals = case;
        var call: Bytes = .{};
        try note_call(&call, name, count);
        const result = try bytes.answer("handle_render", call.slice());
        try testing.expectEqual(wire.ResultFlag.success, result.flag);
        var reader: Reader = .{ .bytes = result.data };
        try bytes.said_expect(&reader, .{ .status = status });
        try bytes.pieces_expect(&reader, &.{.{ .signals, signals }});
    }
}

/// The args of `sign_in` whose code is `code_user`'s, or no one's.
fn sign_in_call(call: *Bytes, user: u128, code_user: ?[]const u8) void {
    call.handle_render(
        user,
        @intFromEnum(project.Operation.sign_in),
        0,
        "{\"code\":\"123456\"}",
    );
    call.raw(&.{2});
    call.rows(&.{"email"}, if (user == 0) 0 else 1);
    if (user != 0) call.cell(.{ .text = "a@b" });
    call.rows(&.{ "user_id", "sent_at" }, if (code_user == null) 0 else 1);
    if (code_user) |text| {
        call.cell(.{ .text = text });
        call.cell(.{ .integer = 5 });
    }
}

test "handle_render: a sign-in is the session's, its time in microseconds" {
    var call: Bytes = .{};
    sign_in_call(&call, 0, bytes.id_text);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    var reader: Reader = .{ .bytes = result.data };
    try bytes.said_expect(&reader, .{
        .status = "ok",
        .session = .sign_in,
        .user = bytes.id,
        .writes = 1,
    });
    const sql = "INSERT INTO sign_ins (user_id, at_us, item_id) VALUES (?1, ?2, ?3)";
    try reader.statement_expect(sql, &.{
        .{ .text = bytes.id_text }, .{ .integer = bytes.now_us }, .null,
    });
    try bytes.pieces_expect(&reader, &.{
        .{ .js, "{\"code\":\"location.assign(to)\",\"values\":{\"to\":\"/\"}}" },
    });

    // Signed in already, and a code no one was sent: no session change.
    for ([_]struct { u128, []const u8 }{
        .{ bytes.user, "signed_in_already" }, .{ 0, "code_unknown" },
    }) |case| {
        var other: Bytes = .{};
        sign_in_call(&other, case[0], null);
        const refused = try bytes.answer("handle_render", other.slice());
        try testing.expectEqual(wire.ResultFlag.success, refused.flag);
        var refused_reader: Reader = .{ .bytes = refused.data };
        try bytes.said_expect(&refused_reader, .{ .status = case[1] });
    }
}

/// One CALL of each kind, small and large, answered and refused.
const History = enum {
    read,
    read_missing,
    note,
    note_long,
    note_too_many,
    note_over_list,
    sign_in,
    sign_in_malformed,
    route_note,
    route_none,
    not_utf8,
    unknown,

    fn args(history: History, call: *Bytes) ![]const u8 {
        const get_item = @intFromEnum(project.Operation.get_item);
        switch (history) {
            .read, .read_missing => {
                call.handle_render(0, get_item, bytes.id, "{}");
                call.raw(&.{1});
                call.rows(&item_columns, if (history == .read) 1 else 0);
                if (history == .read) {
                    call.cell(.{ .text = "Mug" });
                    call.cell(.{ .integer = 1 });
                    call.cell(.{ .float = 0.5 });
                    call.cell(.{ .integer = 1 });
                }
                return "handle_render";
            },
            .note => try note_call(call, "Short", 1),
            .note_long => try note_call(call, "Long, \\u00e9 and longer" ** 40, 2),
            .note_too_many => try note_call(call, "Refused", 3),
            // More rows than the list holds: read, and refused.
            .note_over_list => try note_call(call, "Refused", 5),
            .sign_in => sign_in_call(call, 0, bytes.id_text),
            // The first of its rows read, the second not of its type.
            .sign_in_malformed => sign_in_call(call, bytes.user, "not an id"),
            .route_note => {
                call.route_prefetch(0, 2, "/notes?pinned=" ++ "p" ** 300, "{\"name\":\"N\"}");
                return "route_prefetch";
            },
            .route_none => {
                call.route_prefetch(0, 2, "/notes", "{\"name\":7}");
                return "route_prefetch";
            },
            .not_utf8 => {
                call.route_prefetch(0, 2, "/notes", "{\"name\":\"" ++ "\xff" ** 30 ++ "\"}");
                return "route_prefetch";
            },
            .unknown => {
                call.handle_render(0, 77, 0, "{}");
                return "handle_render";
            },
        }
        return "handle_render";
    }
};

test "the same CALL gives the same bytes after any other CALL" {
    var alone: [std.enums.values(History).len]Bytes = undefined;
    for (std.enums.values(History), &alone) |history, *kept| {
        kept.* = .{};
        var call: Bytes = .{};
        const name = try history.args(&call);
        const result = try bytes.answer(name, call.slice());
        kept.raw(&.{@intFromEnum(result.flag)});
        kept.raw(result.data);
        try testing.expect(kept.used > 1);
    }
    // Each after each, itself among them.
    for (std.enums.values(History)) |before| {
        for (std.enums.values(History), &alone) |history, *kept| {
            var first: Bytes = .{};
            const first_name = try before.args(&first);
            _ = try bytes.answer(first_name, first.slice());

            var call: Bytes = .{};
            const name = try history.args(&call);
            const result = try bytes.answer(name, call.slice());
            try testing.expectEqual(kept.buffer[0], @intFromEnum(result.flag));
            try testing.expectEqualSlices(u8, kept.slice()[1..], result.data);
        }
    }
}

test "the memory of a CALL is found used while it runs" {
    // The check every test makes when a CALL is answered
    // (`memory.untouched`) sees what is left: a value, a statement.
    try testing.expect(adapter.memory.untouched());
    const values = try adapter.memory.allocator().alloc(u8, 3);
    try testing.expect(!adapter.memory.untouched());
    // Given back, its bytes are still written over.
    values[1] = 7;
    try testing.expect(adapter.memory.allocator().resize(values, 0));
    adapter.memory.clear();
    try testing.expect(adapter.memory.untouched());

    var db: t.Db = .{};
    db.execute("DELETE FROM notes", .{}, .{ .rows = .any });
    try testing.expect(!adapter.memory.untouched());
    adapter.memory.clear();

    var page: t.Page = .{};
    page.html("<p>", .{});
    try testing.expect(!adapter.memory.untouched());
    adapter.memory.clear();
    try testing.expect(adapter.memory.untouched());
}
