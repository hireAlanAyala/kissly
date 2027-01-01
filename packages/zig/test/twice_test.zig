//! A request of two trips runs its prefetch twice: once to say what it
//! reads, and again, when the rows are there, to say how many rows each
//! list may hold. Both runs are given the same, so they ask for the same;
//! and a second one that asks for other reads than the rows that came
//! fails the request.

const std = @import("std");
const testing = std.testing;
const protocol = @import("protocol");
const adapter = @import("adapter");
const app = @import("actions").actions;
const t = @import("kissly");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;
const Reader = bytes.Reader;

const wire = protocol.wire;

/// What each run of the prefetch below asked for, in order.
var runs: [2]Bytes = undefined;
var runs_count: u8 = 0;

/// What the second run does otherwise than the first.
var second: enum { same, read_more, list_shorter } = .same;

const Row = struct { value: []const u8 };
const Prefetch = struct { account: ?Row, code: []const Row };
const Data = struct { text: []const u8 };
const Status = enum { ok, code_unknown, signed_in_already };

/// The app's own actions but for one, whose reads are made of all that a
/// prefetch is given.
const Twice = adapter.AdapterType(struct {
    pub const get_item = app.get_item;
    pub const add_note = app.add_note;
    pub const list_notes = app.list_notes;
    pub const leap = app.leap;
    pub const start_job = app.start_job;
    pub const keep_file = app.keep_file;
    pub const sign_in = struct {
        const Context = t.HandlerContext(Prefetch, Data, Status);

        pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
            return t.Message.init(.sign_in, bytes.id_text, Data{ .text = body });
        }

        pub fn prefetch(ctx: t.RequestContext(Data), storage: *t.Storage) t.Queries(Prefetch) {
            const run = &runs[runs_count];
            runs_count += 1;
            const other = runs_count == 2 and second != .same;

            var token: [16]u8 = undefined;
            ctx.random.bytes("token", &token);
            const account = storage.query(
                Row,
                "SELECT value FROM a WHERE id = ?1 AND visitor = ?2 AND user = ?3 AND text = ?4",
                .{ ctx.id, ctx.visitor, ctx.user, ctx.data.text },
            );
            const sql = "SELECT value FROM b WHERE at < ?1 AND at_us < ?2 AND id = ?3 " ++
                "AND token = ?4 AND die = ?5 LIMIT 3";
            const given = .{
                ctx.now,
                ctx.now_us,
                ctx.random.id("note"),
                t.Blob{ .bytes = &token },
                ctx.random.int("die", 1 << 32),
            };
            const code = if (other and second == .list_shorter)
                storage.query_all(Row, 1, sql, given)
            else
                storage.query_all(Row, 3, sql, given);
            if (other and second == .read_more) _ = storage.query(Row, "SELECT 3", .{});

            run.* = .{};
            for (storage.asked[0..storage.count]) |*asked| run.raw(asked.bytes());
            return .{ .account = account, .code = code };
        }

        pub fn handle(_: Context, _: *t.Db) t.HandleResult {
            return .{ .status = .ok };
        }

        pub fn render(ctx: Context, page: *t.Page) void {
            page.sig(.{ .rows = ctx.prefetched.code.len });
        }
    };
});

var out: [wire.frame_max]u8 = undefined;

/// Answer a CALL with the actions above: its flag and its data.
fn answer(call: []const u8, args: []const u8) !wire.ResultPayload {
    const answered = Twice.answer(call, 1, args, &out);
    try testing.expect(adapter.memory.untouched());
    const frame = wire.parse_sidecar_frame(answered) orelse return error.TestNoFrame;
    return wire.parse_result_payload(frame.payload) orelse error.TestNoPayload;
}

const Trip = struct {
    rows: u32 = 2,
    /// Another operation's: its time, its user and its seed.
    other: bool = false,
};

/// Run a request of two trips, the second as the server makes it of the
/// first one's answer: the same context, and the id and the data that the
/// route gave.
fn request(trip: Trip) !wire.ResultPayload {
    runs_count = 0;
    var first: Bytes = .{};
    first.route_prefetch(bytes.user, 2, "/sign-in", "a \"b\"");
    const routed = try answer("route_prefetch", first.slice());
    try testing.expectEqual(wire.ResultFlag.success, routed.flag);
    try testing.expectEqual(1, runs_count);

    var reader: Reader = .{ .bytes = routed.data };
    const operation = reader.int(u16, .big);
    const id = reader.int(u128, .little);
    var call: Bytes = .{};
    call.handle_render(bytes.user, operation, id, reader.sized());
    // The answer holds what this run asked for, each read after its mode.
    try testing.expectEqual(2, reader.int(u8, .big));
    var asked: Bytes = .{};
    for (0..2) |_| {
        _ = reader.take(1);
        const start = reader.pos;
        _ = reader.sized();
        for (0..reader.int(u8, .big)) |_| {
            reader.pos = wire.read_value(reader.bytes, reader.pos).?.pos;
        }
        asked.raw(reader.bytes[start..reader.pos]);
    }
    try testing.expectEqualSlices(u8, asked.slice(), runs[0].slice());

    if (trip.other) call.buffer[7] +%= 1;
    call.raw(&.{2});
    call.rows(&.{"value"}, 0);
    call.rows(&.{"value"}, trip.rows);
    for (0..trip.rows) |_| call.cell(.{ .text = "v" });
    const result = try answer("handle_render", call.slice());
    try testing.expectEqual(2, runs_count);
    return result;
}

test "a prefetch asks for the same on both trips, made of all that it is given" {
    const result = try request(.{});
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    try testing.expectEqualSlices(u8, runs[0].slice(), runs[1].slice());

    // Each thing it is given is in what it asked for: one that was not the
    // same on the second trip would be seen.
    for ([_]wire.Value{
        .{ .text = bytes.id_text },
        .{ .text = "212223242526272829" ++ "2a2b2c2d2e2f30" },
        .{ .text = "0000000000000000000000000000beef" },
        .{ .text = "a \"b\"" },
        .{ .integer = @divFloor(bytes.now_us, 1000) },
        .{ .integer = bytes.now_us },
    }) |value| {
        var cell: Bytes = .{};
        cell.cell(value);
        try testing.expect(std.mem.indexOf(u8, runs[1].slice(), cell.slice()) != null);
    }

    // Of another operation's time it asks for others.
    _ = try request(.{ .other = true });
    try testing.expect(!std.mem.eql(u8, runs[0].slice(), runs[1].slice()));
}

test "a second run that asks for other reads than the rows that came is refused by name" {
    defer second = .same;

    for ([_]struct { @TypeOf(second), wire.FailureClass, []const u8 }{
        .{ .read_more, .threw, "[prefetch] .sign_in: it asks for a read it does not return: " ++
            "SELECT 3" },
        .{ .list_shorter, .limit, "[prefetch] .sign_in: `code`: 2 rows, and its " ++
            "storage.query_all gives at most 1: give the SQL a LIMIT of no more" },
    }) |case| {
        const how, const class, const words = case;
        second = how;
        const result = try request(.{});
        try testing.expectEqual(wire.ResultFlag.failure, result.flag);
        const failure = wire.parse_failure(result.data) orelse return error.TestNoFailure;
        try testing.expectEqualStrings(words, failure.text);
        try testing.expectEqual(class, failure.class);

        second = .same;
        const next = try request(.{});
        try testing.expectEqual(wire.ResultFlag.success, next.flag);
    }
}
