//! The bytes the adapter writes and reads, held to the vectors every
//! adapter is held to (`packages/vectors/`), which the server's own code
//! wrote. A vector's values are given to the adapter's encoders, and the
//! bytes that come out are the vector's.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const protocol = @import("protocol");
const stdx = @import("stdx");
const adapter = @import("adapter");
const t = @import("kissly");

const Adapter = @import("bytes.zig").Adapter;

const wire = protocol.wire;
const Frame = adapter.encode.Frame;
const JsonObject = std.json.ObjectMap;

/// The vectors as this build was given them.
const vectors_built = .{
    .{ "frames.json", @embedFile("frames.json") },
    .{ "param_vectors.json", @embedFile("param_vectors.json") },
    .{ "json_vectors.json", @embedFile("json_vectors.json") },
    .{ "answer_vectors.json", @embedFile("answer_vectors.json") },
    .{ "random_vectors.json", @embedFile("random_vectors.json") },
    .{ "query_param_vectors.json", @embedFile("query_param_vectors.json") },
    .{ "primitives.json", @embedFile("primitives.json") },
    .{ "row_sets.bin", @embedFile("row_sets.bin") },
    .{ "registry_checksum.json", @embedFile("registry_checksum.json") },
    .{ "route_match_vectors.json", @embedFile("route_match_vectors.json") },
    .{ "route_table_vectors.json", @embedFile("route_table_vectors.json") },
    .{ "method_vectors.json", @embedFile("method_vectors.json") },
    .{ "pack_name_vectors.json", @embedFile("pack_name_vectors.json") },
    .{ "worker_result_vectors.json", @embedFile("worker_result_vectors.json") },
};

/// The most bytes of one file of vectors.
const vectors_size_max = 4 * 1024 * 1024;

/// What a vector says of a frame's fields, read out by name.
const Vector = struct {
    fields: []const std.json.Value,
    bytes: []const u8,

    fn field(vector: *const Vector, name: []const u8) std.json.Value {
        for (vector.fields) |each| {
            const object = each.object;
            if (std.mem.eql(u8, object.get("name").?.string, name)) return object.get("value").?;
        }
        std.debug.panic("the vector has no field {s}", .{name});
    }

    /// Whole numbers are JSON's, or text when they are ids or past 2^53.
    fn int(vector: *const Vector, comptime Int: type, name: []const u8) Int {
        return switch (vector.field(name)) {
            .integer => |integer| @intCast(integer),
            .string => |text| std.fmt.parseInt(Int, text, 10) catch unreachable,
            .number_string => |text| std.fmt.parseInt(Int, text, 10) catch unreachable,
            else => unreachable,
        };
    }

    /// An id is its 32 hex digits.
    fn id(vector: *const Vector, name: []const u8) u128 {
        return std.fmt.parseInt(u128, vector.field(name).string, 16) catch unreachable;
    }

    fn field_bytes(vector: *const Vector, arena: std.mem.Allocator, name: []const u8) []const u8 {
        return hex_bytes(arena, vector.field(name).string);
    }
};

fn hex_bytes(arena: std.mem.Allocator, hex: []const u8) []const u8 {
    const bytes = arena.alloc(u8, @divExact(hex.len, 2)) catch @panic("OOM");
    return std.fmt.hexToBytes(bytes, hex) catch unreachable;
}

/// The vectors of a file: of the folder KIT_VECTORS names, when it is
/// set, and else those the build was given.
pub fn document(arena: std.mem.Allocator, comptime file: []const u8) !JsonObject {
    const text = try content_of(arena, file);
    return (try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{})).object;
}

/// The bytes of a file of vectors.
pub fn content_of(arena: std.mem.Allocator, comptime file: []const u8) ![]const u8 {
    if (std.posix.getenv("KIT_VECTORS")) |folder| return std.fs.cwd().readFileAlloc(
        arena,
        try std.fs.path.join(arena, &.{ folder, file }),
        vectors_size_max,
    );
    return inline for (vectors_built) |built| {
        const name, const content = built;
        if (comptime std.mem.eql(u8, name, file)) break @as([]const u8, content);
    } else comptime unreachable;
}

/// The frames the tests below hold, each by the name it is looked up by.
const frames_held = [_][]const u8{
    "route_prefetch: a request of two trips, its first",
    "handle_render: one trip, with its route section",
    "handle_render: a request's second trip",
    "handle_render: no browser",
    "route_prefetch's answer",
    "handle_render's answer, rerouted",
    "route_declined: the action's route returned null",
    "route_declined: the action's route returned nothing",
    "route_declined: the action's route returned an id that is none",
    "route_declined: no route takes the request",
    "handle_render's answer: a refusal that keeps its write",
    "handle_render's answer: a revoke, and a sign-in after it",
    "handle_render's answer: a read, no change",
    "failure, threw:",
    "failure, assertion:",
    "failure, limit:",
    "failure, call_unreadable:",
    "READY: a request process",
    "READY: a worker process",
    "handle_render: two fields of its data are packed files",
    "submitted_prefetch",
    "submitted_prefetch's answer",
    "a worker's CALL",
    "QUERY: a worker's db.query",
    "QUERY_RESULT: a worker's query answered",
    "QUERY_RESULT: a worker's query that did not run",
    "handle_render's answer: every part",
    "handle_render's answer: a file, saved under a name",
    "handle_render's answer: a file, shown",
    "handle_render's answer: a write, and two packed files deleted",
    "a worker's RESULT: it named no action",
    "a worker's RESULT: it named an action",
    "a worker's RESULT: it threw",
    "a worker's RESULT: an assertion failed",
};

test "frames.json: every frame is held by a test here" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try document(arena_state.allocator(), "frames.json");
    const frames = all.get("frames").?.array.items;
    for (frames) |each| {
        const name = each.object.get("name").?.string;
        errdefer std.debug.print("the frame: {s}\n", .{name});
        var held: u32 = 0;
        for (frames_held) |beginning| held += @intFromBool(named(name, beginning));
        try testing.expectEqual(1, held);
    }
    try testing.expectEqual(frames_held.len, frames.len);
}

/// Whether a frame's name is `beginning`, or goes on after it with more
/// about the same frame: a comma, a colon or a bracket, and not the `'s`
/// of another frame.
fn named(name: []const u8, beginning: []const u8) bool {
    if (!std.mem.startsWith(u8, name, beginning)) return false;
    if (name.len == beginning.len) return true;
    return switch (name[beginning.len]) {
        ',', ':', ' ' => true,
        else => false,
    };
}

/// The frame whose name begins so.
fn vector_find(arena: std.mem.Allocator, name: []const u8) !Vector {
    // One that is looked up is on the list of those held.
    for (frames_held) |held| {
        if (std.mem.eql(u8, held, name)) break;
    } else return error.TestVectorNotListed;
    const all = try document(arena, "frames.json");
    try testing.expectEqual(wire.protocol_version, all.get("protocol_version").?.integer);
    for (all.get("frames").?.array.items) |each| {
        const frame = each.object;
        if (!named(frame.get("name").?.string, name)) continue;
        const bytes = hex_bytes(arena, frame.get("hex").?.string);
        try testing.expectEqual(bytes.len, @as(usize, @intCast(frame.get("length").?.integer)));
        return .{ .fields = frame.get("fields").?.array.items, .bytes = bytes };
    }
    std.debug.print("no frame is named {s}\n", .{name});
    return error.TestVectorMissing;
}

var frame_buffer: [wire.frame_max]u8 = undefined;

fn frame_expect(vector: *const Vector, frame: *const Frame) !void {
    try testing.expectEqual(null, adapter.memory.refused());
    try testing.expectEqualSlices(u8, vector.bytes, frame.buffer[0..frame.used]);
}

/// A row the declared reads of a test give: any will do.
const Row = struct { id: u128 };

test "frames.json: a route's result, its declarations and its reads' names" {
    try route_result_expect("route_prefetch's answer", .success);
    try route_result_expect("handle_render's answer, rerouted", .rerouted);
}

fn route_result_expect(name: []const u8, flag: wire.ResultFlag) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, name);
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), flag);
    adapter.encode.route_result(
        &frame,
        vector.int(u16, "route_result.operation"),
        vector.id("route_result.id"),
        vector.field_bytes(arena, "route_result.body"),
    );
    try declarations_write(arena, &vector, "route_result.declarations", &frame);
    try frame_expect(&vector, &frame);
}

test "frames.json: what a submitted action's first trip declares" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "submitted_prefetch's answer");
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
    try declarations_write(arena, &vector, "declarations", &frame);
    try frame_expect(&vector, &frame);
}

/// The two reads a developer would write for the vector's declarations,
/// and their names, into the frame.
fn declarations_write(
    arena: std.mem.Allocator,
    vector: *const Vector,
    comptime prefix: []const u8,
    frame: *Frame,
) !void {
    var storage: t.Storage = .{};
    const counts = [_]u32{
        vector.int(u32, prefix ++ ".query_count"),
        vector.int(u32, prefix ++ ".key_count"),
    };
    try testing.expectEqual([_]u32{ 2, 2 }, counts);
    frame.byte(2);
    for (0..2) |index| {
        const sql = try declared(arena, vector, prefix ++ ".queries", index, "sql");
        const parameter =
            try declared(arena, vector, prefix ++ ".queries", index, "parameters[0].text");
        if (index == 0) {
            const parsed: ?u128 = stdx.parse_uuid(parameter);
            const read = adapter.storage.row_ask(&storage, Row, sql, .{parsed.?});
            try testing.expectEqual(0, read.number);
        } else {
            const read = adapter.storage.list_ask(&storage, Row, 10, sql, .{parameter});
            try testing.expectEqual(1, read.number);
        }
        const mode = try declared_mode(vector, prefix ++ ".queries", index);
        adapter.encode.declaration(frame, mode, storage.asked[index].bytes());
    }
    frame.byte(2);
    for (0..2) |index| {
        const key = try declared(arena, vector, prefix ++ ".keys", index, "key");
        adapter.encode.key(frame, key, try declared_mode(vector, prefix ++ ".keys", index));
    }
}

fn declared(
    arena: std.mem.Allocator,
    vector: *const Vector,
    list: []const u8,
    index: usize,
    field: []const u8,
) ![]const u8 {
    const name = "{s}[{d}].{s}";
    return vector.field_bytes(arena, try std.fmt.allocPrint(arena, name, .{ list, index, field }));
}

fn declared_mode(vector: *const Vector, list: []const u8, index: usize) !wire.QueryMode {
    var name: [80]u8 = undefined;
    const mode = vector.int(u8, try std.fmt.bufPrint(&name, "{s}[{d}].mode", .{ list, index }));
    return std.meta.intToEnum(wire.QueryMode, mode);
}

test "frames.json: a route that declines: by its action, by its id, and by none" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_][]const u8{
        "route_declined: the action's route returned null",
        "route_declined: the action's route returned nothing",
        "route_declined: the action's route returned an id that is none",
        "route_declined: no route takes the request",
    }) |name| {
        const vector = try vector_find(arena, name);
        var frame: Frame = .{ .buffer = &frame_buffer };
        adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .route_declined);
        const decline = vector.int(u8, "route_declined.decline");
        adapter.encode.route_declined(&frame, .{
            .decline = try std.meta.intToEnum(wire.RouteDecline, decline),
            .operation = vector.int(u16, "route_declined.operation"),
            .text = vector.field_bytes(arena, "route_declined.id"),
        });
        try frame_expect(&vector, &frame);
    }
}

test "frames.json: a handle's answer, a page of two pieces" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "handle_render's answer: a read, no change");
    var page: t.Page = .{};
    page.html(vector.field_bytes(arena, "handle.items[0].bytes"), .{});
    page.html(vector.field_bytes(arena, "handle.items[1].bytes"), .{});
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
    adapter.encode.handle_answer(&frame, .{
        .status = vector.field_bytes(arena, "handle.status"),
        .pieces_count = page.count,
        .pieces = adapter.memory.page[0..adapter.memory.page_used],
    });
    try frame_expect(&vector, &frame);
}

test "frames.json: a refusal that keeps its write, and signs the visitor out" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "handle_render's answer: a refusal that keeps its write");
    var db: t.Db = .{};
    adapter.storage.write_add(
        &db,
        vector.field_bytes(arena, "handle.writes[0].sql"),
        .{vector.field_bytes(arena, "handle.writes[0].parameters[0].text")},
        .{},
    );
    try testing.expectEqual(1, db.count);
    var page: t.Page = .{};
    page.html(vector.field_bytes(arena, "handle.items[0].bytes"), .{});
    try testing.expectEqual(null, adapter.memory.refused());
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
    adapter.encode.handle_answer(&frame, .{
        .status = vector.field_bytes(arena, "handle.status"),
        .session = .sign_out,
        .keep = true,
        .writes = &.{.{
            .statement = db.writes[0].statement.bytes(),
            .rows = db.writes[0].rows,
        }},
        .pieces_count = page.count,
        .pieces = adapter.memory.page[0..adapter.memory.page_used],
    });
    try frame_expect(&vector, &frame);
}

test "frames.json: a handle that revokes a user and signs one in" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const name = "handle_render's answer: a revoke, and a sign-in after it";
    const vector = try vector_find(arena, name);
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
    adapter.encode.handle_answer(&frame, .{
        .status = vector.field_bytes(arena, "handle.status"),
        .session = .revoke_sign_in,
        .user = vector.id("handle.session_user"),
    });
    try frame_expect(&vector, &frame);
}

test "frames.json: a failure of each class" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_]struct { []const u8, wire.FailureClass }{
        .{ "failure, threw:", .threw },
        .{ "failure, assertion:", .assertion },
        .{ "failure, limit:", .limit },
        .{ "failure, call_unreadable:", .call_unreadable },
    }) |case| {
        const name, const class = case;
        const vector = try vector_find(arena, name);
        var frame: Frame = .{ .buffer = &frame_buffer };
        adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .failure);
        adapter.encode.failure(
            &frame,
            class,
            vector.field_bytes(arena, "failure.place"),
            vector.field_bytes(arena, "failure.text"),
        );
        try frame_expect(&vector, &frame);
    }
}

test "frames.json: the READY of each process" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    for ([_]struct { []const u8, wire.ProcessRole }{
        .{ "READY: a request process", .requests },
        .{ "READY: a worker process", .worker },
    }) |case| {
        const name, const role = case;
        const vector = try vector_find(arena_state.allocator(), name);
        var bytes: [wire.ready_frame_size]u8 = undefined;
        adapter.encode.ready(&bytes, .{
            .registry_checksum = vector.int(u32, "ready.registry_checksum"),
            .process = vector.int(u64, "ready.process"),
            .handlers_fingerprint = vector.id("ready.handlers_fingerprint"),
            .build_digest = vector.id("ready.build_digest"),
            .role = role,
        });
        try testing.expectEqualSlices(u8, vector.bytes, &bytes);
    }
}

// The rows of a CALL's vector are read by the reader the adapter reads
// every CALL's with, into a row that has a field of each type.
const VectorRow = struct {
    id: u128,
    name: []const u8,
    price_cents: i64,
    weight: f64,
    image: t.Blob,
    note: ?[]const u8,
};
const CountRow = struct { count: i64 };
const VectorRows = struct { items: []const VectorRow, none: ?Row };
const VectorRowsOneTrip = struct { items: []const VectorRow, counted: ?CountRow };

/// A CALL of the vectors up to its args' first field after the context:
/// its name, its request and who asks, each held to the vector.
fn call_expect(vector: *const Vector, name: []const u8) !adapter.call.Taker {
    const call = adapter.replay_pipe.call_read(vector.bytes) orelse return error.TestNoCall;
    try testing.expectEqualStrings(name, call.name);
    try testing.expectEqual(vector.int(u64, "request_id"), call.request_id);

    const asked = wire.operation_context_read(call.args) orelse return error.TestNoContext;
    var buffer: [64]u8 = undefined;
    const Of = struct {
        fn of(into: []u8, call_name: []const u8, field: []const u8) ![]const u8 {
            return std.fmt.bufPrint(into, "{s}.context.{s}", .{ call_name, field });
        }
    };
    try testing.expectEqual(
        vector.int(i64, try Of.of(&buffer, name, "now_us")),
        asked.now_us,
    );
    try testing.expectEqual(vector.id(try Of.of(&buffer, name, "visitor")), asked.visitor);
    try testing.expectEqual(vector.id(try Of.of(&buffer, name, "user")), asked.user);
    const seed = vector.field(try Of.of(&buffer, name, "seed")).string;
    try testing.expectEqualStrings(seed, &std.fmt.bytesToHex(asked.seed, .lower));
    try testing.expectEqual(
        vector.id(try Of.of(&buffer, name, "dispatch_page")),
        asked.dispatch.page,
    );
    try testing.expectEqual(
        vector.int(u32, try Of.of(&buffer, name, "dispatch_order")),
        asked.dispatch.order,
    );
    return .{ .bytes = call.args, .pos = wire.operation_context_size };
}

test "frames.json: a request's first trip" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "route_prefetch: a request of two trips, its first");
    var taker = try call_expect(&vector, "route_prefetch");
    const args = adapter.call.RoutePrefetch.read(&taker);
    try testing.expect(taker.finished("route_prefetch"));
    try testing.expectEqual(vector.int(u8, "route_prefetch.method"), args.method);
    const path = vector.field_bytes(arena, "route_prefetch.path");
    try testing.expectEqualStrings(path, args.target);
    const body = vector.field_bytes(arena, "route_prefetch.body");
    try testing.expectEqualStrings(body, args.body);
}

/// The args of a handle_render before its rows, held to the vector.
fn handle_render_expect(
    arena: std.mem.Allocator,
    vector: *const Vector,
    taker: *adapter.call.Taker,
) !adapter.call.HandleRender {
    const args = adapter.call.HandleRender.read(taker);
    try testing.expect(!taker.short);
    try testing.expectEqual(vector.int(u16, "handle_render.operation"), args.operation);
    try testing.expectEqual(vector.id("handle_render.id"), args.id);
    const body = vector.field_bytes(arena, "handle_render.body");
    try testing.expectEqualStrings(body, args.body);
    try testing.expectEqualStrings("", args.packs);
    return args;
}

/// The cells of the first row set, each of a type, held to the vector.
fn items_expect(arena: std.mem.Allocator, vector: *const Vector, items: []const VectorRow) !void {
    const count = vector.int(u32, "handle_render.row_sets[0].row_count");
    try testing.expectEqual(count, items.len);
    for (items, 0..) |item, index| {
        const cell = struct {
            fn of(a: std.mem.Allocator, row: usize, column: u8, kind: []const u8) ![]const u8 {
                const name = "handle_render.row_sets[0].rows[{d}].cells[{d}].{s}";
                return std.fmt.allocPrint(a, name, .{ row, column, kind });
            }
        }.of;
        const id_text = vector.field_bytes(arena, try cell(arena, index, 0, "text"));
        try testing.expectEqual(stdx.parse_uuid(id_text).?, item.id);
        const name = vector.field_bytes(arena, try cell(arena, index, 1, "text"));
        try testing.expectEqualStrings(name, item.name);
        const price = vector.int(i64, try cell(arena, index, 2, "integer"));
        try testing.expectEqual(price, item.price_cents);
        const weight = vector.field(try cell(arena, index, 3, "float")).string;
        const weight_bits = try std.fmt.parseInt(u64, weight, 16);
        try testing.expectEqual(weight_bits, @as(u64, @bitCast(item.weight)));
        const image = vector.field_bytes(arena, try cell(arena, index, 4, "blob"));
        try testing.expectEqualSlices(u8, image, item.image.bytes);
    }
}

test "frames.json: a request of one trip: its route, what its reads were given, its rows" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "handle_render: one trip, with its route section");
    var taker = try call_expect(&vector, "handle_render");
    const args = try handle_render_expect(arena, &vector, &taker);
    try testing.expectEqual(vector.int(u8, "handle_render.method"), args.route[0]);
    const path = vector.field_bytes(arena, "handle_render.path");
    try testing.expectEqualStrings(path, args.route[1..]);

    // What the server gave the reads is what two reads of an action's,
    // asked with the same values, declare: the adapter compares the two.
    const first = "handle_render.queries[0].parameters[0].text";
    const second = "handle_render.queries[1].parameters";
    try testing.expectEqual(2, vector.int(u8, "handle_render.query_count"));
    var storage: t.Storage = .{};
    _ = storage.query(Row, "X", .{stdx.parse_uuid(vector.field_bytes(arena, first)).?});
    _ = storage.query(Row, "Y", .{
        vector.int(i64, second ++ "[0].integer"),        null,
        vector.field_bytes(arena, second ++ "[2].text"),
    });
    try testing.expectEqual(2, storage.count);
    const given = try std.mem.concat(arena, u8, &.{
        &.{2}, storage.asked[0].parameters(), storage.asked[1].parameters(),
    });
    try testing.expectEqualSlices(u8, given, args.params);

    var rows: adapter.Rows = .{ .bytes = taker.bytes, .pos = taker.pos };
    var read: VectorRowsOneTrip = undefined;
    rows.read_all(VectorRowsOneTrip, &.{ 1, 1 }, &read);
    try testing.expectEqual(null, adapter.memory.refused());
    try items_expect(arena, &vector, read.items);
    try testing.expectEqual(null, read.items[0].note);
    const count = vector.int(i64, "handle_render.row_sets[1].rows[0].cells[0].integer");
    try testing.expectEqual(count, read.counted.?.count);
}

test "frames.json: a second trip's rows, a cell of every type" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "handle_render: a request's second trip");
    var taker = try call_expect(&vector, "handle_render");
    const args = try handle_render_expect(arena, &vector, &taker);
    try testing.expectEqualStrings("", args.route);
    try testing.expectEqualStrings("", args.params);
    var rows: adapter.Rows = .{ .bytes = taker.bytes, .pos = taker.pos };
    var read: VectorRows = undefined;
    rows.read_all(VectorRows, &.{ 2, 1 }, &read);
    try testing.expectEqual(null, adapter.memory.refused());

    try items_expect(arena, &vector, read.items);
    try testing.expectEqual(null, read.items[0].note);
    const note = vector.field_bytes(arena, "handle_render.row_sets[0].rows[1].cells[5].text");
    try testing.expectEqualStrings(note, read.items[1].note.?);
    try testing.expectEqual(null, read.none);
}

test "frames.json: a second trip with no visitor, of an action that reads nothing" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "handle_render: no browser");
    var taker = try call_expect(&vector, "handle_render");
    const args = try handle_render_expect(arena, &vector, &taker);
    try testing.expectEqualStrings("", args.route);
    try testing.expectEqualStrings("", args.params);
    var rows: adapter.Rows = .{ .bytes = taker.bytes, .pos = taker.pos };
    var read: struct {} = undefined;
    rows.read_all(@TypeOf(read), &.{}, &read);
    try testing.expectEqual(null, adapter.memory.refused());
}

/// The rows of param_vectors.json compared so far.
var rows_compared: u32 = 0;

test "param_vectors.json: each value, source and list a statement binds" {
    rows_compared = 0;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const all = try document(arena, "param_vectors.json");
    const values = all.get("values").?.array.items;
    try testing.expect(values.len >= 18);
    for (values) |each| {
        const row = each.object;
        if (try skipped(row)) continue;
        try expect_bound(arena, row, parameter_bytes(arena, row.get("value").?));
    }
    const lists = all.get("lists").?.array.items;
    try testing.expect(lists.len >= 7);
    for (lists) |each| {
        const row = each.object;
        if (try skipped(row)) continue;
        // A list is bound as its JSON text, which the action has.
        try expect_bound(arena, row, statement_bytes(.{row.get("json").?.string}));
    }
    const request = all.get("request").?.object;
    const sources = all.get("sources").?.array.items;
    try testing.expect(sources.len >= 15);
    var ids: u32 = 0;
    for (sources) |each| {
        const row = each.object;
        if (try skipped(row)) continue;
        try expect_bound(arena, row, parameter_bytes(arena, row.get("value").?));
        // An id is given as one, and crosses as its digits.
        const source = row.get("source").?.string;
        for ([_][]const u8{ "id", "visitor", "user" }) |name| {
            if (!std.mem.eql(u8, source, name)) continue;
            const id = stdx.parse_uuid(request.get(name).?.string).?;
            try expect_bound(arena, row, statement_bytes(.{id}));
            ids += 1;
        }
    }
    try testing.expectEqual(3, ids);
    // Counted apart from the loops above: none passes over a row but one
    // the vectors mark.
    var rows: u32 = ids;
    for ([_][]const std.json.Value{ values, lists, sources }) |some| {
        for (some) |each| rows += @intFromBool(!try skipped(each.object));
    }
    try testing.expectEqual(rows, rows_compared);
}

test "param_vectors.json: a cell read as a boolean is 0 or 1, and any other is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const Reads = struct { row: ?struct { v: bool } };
    const cells = (try document(arena, "param_vectors.json")).get("booleans").?.array.items;
    try testing.expect(cells.len >= 8);
    rows_compared = 0;
    for (cells) |each| {
        const row = each.object;
        // The cell is the value the vectors name: of two refused ones, a
        // wrong byte in one would not show in what follows.
        try expect_bound(arena, row, parameter_bytes(arena, row.get("value").?));
        defer adapter.memory.clear();

        // One read, of one column "v" and one row.
        const head = "\x01" ++ "\x00\x01" ++ "\x00\x01v" ++ "\x00\x00\x00\x01";
        const hex = row.get("hex").?.string;
        const bytes = try std.mem.concat(arena, u8, &.{ head, hex_bytes(arena, hex) });
        var rows: adapter.Rows = .{ .bytes = bytes, .pos = 0 };
        var read: Reads = undefined;
        rows.read_all(Reads, &.{1}, &read);
        switch (row.get("boolean").?) {
            .bool => |boolean| {
                try testing.expectEqual(null, adapter.memory.refused());
                try testing.expectEqual(boolean, read.row.?.v);
            },
            .null => try testing.expect(adapter.memory.refused() != null),
            else => unreachable,
        }
    }
    try testing.expectEqual(cells.len, rows_compared);
}

/// Whether a row may be passed over: when the value in it is as another
/// adapter writes it. One for adapters whose language has a single type
/// of number is ours to compare: Zig has two.
fn skipped(row: JsonObject) !bool {
    const skip = (row.get("skip") orelse return false).string;
    if (std.mem.eql(u8, skip, "not the one writing")) return true;
    try testing.expectEqualStrings("one number type", skip);
    return false;
}

fn expect_bound(arena: std.mem.Allocator, row: JsonObject, bound: []const u8) !void {
    defer adapter.memory.clear();

    rows_compared += 1;
    errdefer std.debug.print("the vector: {s}\n", .{row.get("name").?.string});
    try testing.expectEqual(null, adapter.memory.refused());
    try testing.expectEqualSlices(u8, hex_bytes(arena, row.get("hex").?.string), bound);
}

fn parameter_bytes(arena: std.mem.Allocator, value: std.json.Value) []const u8 {
    if (value == .null) return statement_bytes(.{null});
    const object = value.object;
    assert(object.count() == 1);
    const given = object.values()[0];
    const Kind = enum { integer, float_bits, text, blob, boolean };
    return switch (std.meta.stringToEnum(Kind, object.keys()[0]).?) {
        .integer => statement_bytes(.{std.fmt.parseInt(i64, given.string, 10) catch unreachable}),
        .float_bits => statement_bytes(.{@as(f64, @bitCast(
            std.fmt.parseInt(u64, given.string, 16) catch unreachable,
        ))}),
        .text => statement_bytes(.{given.string}),
        .blob => statement_bytes(.{t.Blob{ .bytes = hex_bytes(arena, given.string) }}),
        .boolean => statement_bytes(.{given.bool}),
    };
}

/// The bytes of a statement's one parameter.
fn statement_bytes(parameters: anytype) []const u8 {
    var db: t.Db = .{};
    db.execute("X", parameters, .{});
    if (db.count == 0) return "";
    const bytes = db.writes[0].statement.bytes();
    // [sql_len: 2]["X"][param_count: 1]
    assert(std.mem.eql(u8, bytes[0..4], &.{ 0, 1, 'X', 1 }));
    return bytes[4..];
}

test "json_vectors.json: text as a page writes it for the browser" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try document(arena_state.allocator(), "json_vectors.json");
    const canonical = all.get("canonical").?.array.items;
    try testing.expect(canonical.len >= 6);
    for (canonical) |each| {
        const text = each.object.get("string").?.string;
        const written = each.object.get("written").?.string;
        try json_expect(.browser, written, text);
    }
}

fn json_expect(audience: adapter.json.Audience, expected: []const u8, value: anytype) !void {
    var buffer: [512]u8 = undefined;
    var writer: adapter.json.Writer = .{
        .audience = audience,
        .buffer = &buffer,
        .what = "a test's",
    };
    try writer.value(value, "value", 0);
    try testing.expectEqualStrings(expected, buffer[0..writer.used]);
}

test "json: a route's data as JSON.stringify writes it" {
    // What `node -p 'JSON.stringify(value)'` prints of the same value.
    const written =
        \\{"s":"</script> \u0000\u001f \b\f\n\r\t \"\\ é😀","yes":true,"none":null,
    ++
        \\"big":-9007199254740993,"list":[1,2.5,"x"],"empty":{}}
    ;
    try json_expect(.data, written, .{
        .s = "</script> \x00\x1f \x08\x0c\n\r\t \"\\ é😀",
        .yes = true,
        .none = @as(?u32, null),
        .big = @as(i64, -9007199254740993),
        .list = .{ 1, 2.5, "x" },
        .empty = .{},
    });
    // DEL and the two line separators are left as they are.
    try json_expect(.data, "\"\x7f\u{2028}\u{2029}\"", "\x7f\u{2028}\u{2029}");
    const id: u128 = 0x0102030405060708090a0b0c0d0e0f10;
    try json_expect(.data, "\"0102030405060708090a0b0c0d0e0f10\"", id);
}

test "json: a float is written as JavaScript writes it" {
    // The right side is what `String(value)` gives in node.
    for ([_]struct { f64, []const u8 }{
        .{ 0.0, "0" },
        .{ -0.0, "0" },
        .{ 1.0, "1" },
        .{ -2.5, "-2.5" },
        .{ 0.1, "0.1" },
        .{ 0.000001, "0.000001" },
        .{ 0.00000123, "0.00000123" },
        .{ 0.0000001, "1e-7" },
        .{ 1.5e-7, "1.5e-7" },
        .{ 123456789012345680000.0, "123456789012345680000" },
        .{ 1e21, "1e+21" },
        .{ 1.25e21, "1.25e+21" },
        .{ 1e20, "100000000000000000000" },
        .{ 9007199254740993.0, "9007199254740992" },
        .{ 1234.5678, "1234.5678" },
        .{ 1.7976931348623157e308, "1.7976931348623157e+308" },
        .{ -1.7976931348623157e308, "-1.7976931348623157e+308" },
        .{ 5e-324, "5e-324" },
        .{ -2.2250738585072014e-308, "-2.2250738585072014e-308" },
        .{ -0.0000012345678901234567, "-0.0000012345678901234567" },
    }) |case| {
        const value, const expected = case;
        var buffer: [adapter.json.float_size_max]u8 = undefined;
        try testing.expectEqualStrings(expected, adapter.json.float_text(&buffer, value));
    }
}

test "json: any float reads back as itself" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    for (0..20_000) |_| {
        const value: f64 = @bitCast(prng.random().int(u64));
        if (!std.math.isFinite(value) or value == 0) continue;
        var buffer: [adapter.json.float_size_max]u8 = undefined;
        const text = adapter.json.float_text(&buffer, value);
        try testing.expectEqual(value, try std.fmt.parseFloat(f64, text));
        try testing.expect(try std.json.validate(testing.allocator, text));
    }
}

test "answer_vectors.json: each piece of a page, in the order they were written" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try document(arena_state.allocator(), "answer_vectors.json");
    var kinds_seen = std.EnumSet(wire.ItemKind).initEmpty();
    for (all.get("answers").?.array.items) |answer| {
        defer adapter.memory.clear();

        var page: t.Page = .{};
        const items = answer.object.get("items").?.array.items;
        var count: u32 = 0;
        for (items) |item| {
            const kind = std.meta.stringToEnum(
                wire.ItemKind,
                item.object.get("kind").?.string,
            ).?;
            // The values of these are given as types, not as JSON: below.
            if (kind == .js or kind == .signals) continue;
            page_write(&page, kind, item.object.get("text").?.string);
            kinds_seen.insert(kind);
            count += 1;
        }
        try testing.expectEqual(null, adapter.memory.refused());
        try testing.expectEqual(count, page.count);
        var pos: usize = 0;
        for (items) |item| {
            const kind = std.meta.stringToEnum(
                wire.ItemKind,
                item.object.get("kind").?.string,
            ).?;
            if (kind == .js or kind == .signals) continue;
            pos = try piece_expect(pos, kind, item.object.get("text").?.string);
        }
        try testing.expectEqual(adapter.memory.page_used, pos);
    }
    for ([_]wire.ItemKind{ .html, .append, .prepend, .before, .after, .remove }) |kind| {
        try testing.expect(kinds_seen.contains(kind));
    }
}

fn page_write(page: *t.Page, kind: wire.ItemKind, text: []const u8) void {
    if (kind == .html) return page.html(text, .{});
    if (kind == .remove) return page.remove(text);
    const end = std.mem.indexOfScalar(u8, text, '\n').?;
    const selector, const markup = .{ text[0..end], text[end + 1 ..] };
    switch (kind) {
        .append => page.html(markup, .{ .append = selector }),
        .prepend => page.html(markup, .{ .prepend = selector }),
        .before => page.html(markup, .{ .before = selector }),
        .after => page.html(markup, .{ .after = selector }),
        else => unreachable,
    }
}

/// The piece at `pos` of the page's bytes; where the next begins.
fn piece_expect(pos: usize, kind: wire.ItemKind, text: []const u8) !usize {
    const bytes = adapter.memory.page[pos..];
    try testing.expectEqual(@intFromEnum(kind), bytes[0]);
    const size = std.mem.readInt(u32, bytes[1..5], .big);
    try testing.expectEqualStrings(text, bytes[wire.item_header_size..][0..size]);
    return pos + wire.item_header_size + size;
}

test "answer_vectors.json: signals and code with its values" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const all = try document(arena_state.allocator(), "answer_vectors.json");
    var page: t.Page = .{};
    page.sig(.{ .d = "after1", .n = 2.5, .ok = true });
    page.sig(.{ .message = "Saved" });
    page.sig(.{ .count = 3 });
    try testing.expectEqual(null, adapter.memory.refused());
    var pos: usize = 0;
    var found: u32 = 0;
    for (all.get("answers").?.array.items) |answer| {
        for (answer.object.get("items").?.array.items) |item| {
            if (!std.mem.eql(u8, item.object.get("kind").?.string, "signals")) continue;
            const text = item.object.get("text").?.string;
            // Written by a test's own hand, with escapes no adapter writes.
            if (std.mem.indexOf(u8, text, "u003e") != null) continue;
            pos = try piece_expect(pos, .signals, text);
            found += 1;
        }
    }
    try testing.expectEqual(3, found);
    try testing.expectEqual(adapter.memory.page_used, pos);
}

fn random_name(vector: std.json.Value) []const u8 {
    return vector.object.get("name").?.string;
}

test "random_vectors.json: every value a name gives, and the limits" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const all = try document(arena, "random_vectors.json");
    const derivation = protocol.handler_random;
    for ([_]struct { []const u8, u64 }{
        .{ "name_max", derivation.name_max },
        .{ "bytes_max", derivation.bytes_max },
        .{ "int_bound_max", derivation.int_bound_max },
    }) |limit| {
        const name, const value = limit;
        try testing.expectEqual(value, @as(u64, @intCast(all.get(name).?.integer)));
    }

    // The seed's own derivation is the server's: an adapter is given it.
    const seed = hex_bytes(arena, all.get("seed").?.string)[0..32];
    const random: adapter.context.Random = .{ .seed = seed.* };
    for (all.get("id").?.array.items) |vector| {
        const id = stdx.parse_uuid(vector.object.get("id").?.string).?;
        try testing.expectEqual(id, random.id(random_name(vector)));
    }
    for (all.get("int").?.array.items) |vector| {
        const bound: u64 = @intCast(vector.object.get("n").?.integer);
        const value = random.int(random_name(vector), bound);
        try testing.expectEqual(vector.object.get("value").?.integer, value);
    }
    for (all.get("bytes").?.array.items) |vector| {
        const expected = hex_bytes(arena, vector.object.get("hex").?.string);
        const target = try arena.alloc(u8, @intCast(vector.object.get("n").?.integer));
        random.bytes(random_name(vector), target);
        try testing.expectEqualSlices(u8, expected, target);
    }
    try testing.expectEqual(null, adapter.memory.refused());
}

test "query_param_vectors.json: every parameter of every query, whatever its bytes" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const all = try document(arena, "query_param_vectors.json");
    var not_ascii: u32 = 0;
    for (all.get("vectors").?.array.items, 0..) |vector, index| {
        const query = hex_bytes(arena, vector.object.get("query").?.string);
        errdefer std.debug.print("vector {d}: {s}\n", .{ index, query });

        const read = Adapter.param_read(query, vector.object.get("name").?.string);
        try testing.expectEqual(null, adapter.memory.refused());
        switch (vector.object.get("value").?) {
            .null => try testing.expectEqual(null, read),
            .string => |hex| {
                const value = read orelse return error.TestNoValue;
                try testing.expectEqualSlices(u8, hex_bytes(arena, hex), value);
            },
            else => return error.TestVectorMalformed,
        }
        adapter.memory.clear();
        const ascii = for (query) |byte| {
            if (byte >= 0x80) break false;
        } else true;
        try testing.expectEqual(vector.object.get("ascii").?.bool, ascii);
        if (!ascii) not_ascii += 1;
    }
    // Both the server's reader and the adapter's own had some.
    try testing.expect(not_ascii > 100);
    try testing.expect(not_ascii < all.get("vectors").?.array.items.len);
}

test "a query's value that does not fit the CALL's memory is refused" {
    defer adapter.memory.clear();

    for ([_][]const u8{ "q=abc", "q=ab\xc3\xa9" }) |query| {
        // Room for the first copy, or for none.
        for ([_]usize{ query.len, 0 }) |room| {
            _ = try adapter.memory.allocator().alloc(u8, adapter.memory.arena_size - room);
            const read = Adapter.param_read(query, "q");
            const ascii = std.mem.eql(u8, query, "q=abc");
            try testing.expectEqual(ascii and room > 0, read != null);
            try testing.expectEqual(read == null, adapter.memory.refused() != null);
            adapter.memory.clear();
        }
    }
}

// ---------------------------------------------------------------------
// Workers, the actions they submit, packed files
// ---------------------------------------------------------------------

test "frames.json: a request whose data names two packed files" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const name = "handle_render: two fields of its data are packed files";
    const vector = try vector_find(arena, name);
    var taker = try call_expect(&vector, "handle_render");
    const args = adapter.call.HandleRender.read(&taker);
    try testing.expect(!taker.short);
    try testing.expectEqual(vector.int(u16, "handle_render.operation"), args.operation);
    try testing.expectEqual(vector.id("handle_render.id"), args.id);
    try testing.expectEqualStrings(vector.field_bytes(arena, "handle_render.body"), args.body);
    try testing.expectEqual(vector.int(u16, "handle_render.packs_length"), args.packs.len);
    try testing.expect(adapter.packs.section_check(args.packs));
    // No rows after them.
    try testing.expectEqual(0, taker.take(1)[0]);
    try testing.expect(taker.finished("handle_render"));

    // The data as an action would declare it. A file is a field whose
    // whole text is a name the server vouched for: not one inside a text,
    // not one in a list, and not a name the server did not list.
    const Data = struct {
        title: []const u8,
        photo: []const u8,
        others: []const []const u8,
        scan: []const u8,
        forged: []const u8,
    };
    const data = try std.json.parseFromSliceLeaky(Data, arena, args.body, .{});
    const packs = adapter.packs.of(Data, data, args.packs);
    try testing.expectEqual(null, packs.title);
    try testing.expectEqual(null, packs.forged);
    try testing.expect(!@hasField(@TypeOf(packs), "others"));
    const photo = vector.field_bytes(arena, "handle_render.packs[0].name");
    try testing.expectEqualStrings(photo, packs.photo.?.name);
    try testing.expect(packs.photo.?.public);
    try testing.expectEqual(0xbc55, packs.photo.?.size);
    try testing.expectEqualStrings("jpg", packs.photo.?.kind);
    const scan = vector.field_bytes(arena, "handle_render.packs[1].name");
    try testing.expectEqualStrings(scan, packs.scan.?.name);
    try testing.expect(!packs.scan.?.public);
    try testing.expectEqual(0x0100_0000, packs.scan.?.size);
    try testing.expectEqualStrings("pdf", packs.scan.?.kind);
    try testing.expectEqual(null, adapter.memory.refused());
}

test "frames.json: the first trip of an action the server submits" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "submitted_prefetch");
    var taker = try call_expect(&vector, "submitted_prefetch");
    const args = adapter.call.SubmittedPrefetch.read(&taker);
    try testing.expect(taker.finished("submitted_prefetch"));
    try testing.expectEqual(vector.int(u16, "submitted_prefetch.operation"), args.operation);
    try testing.expectEqual(vector.id("submitted_prefetch.id"), args.id);
    const body = vector.field_bytes(arena, "submitted_prefetch.body");
    try testing.expectEqualStrings(body, args.body);
}

test "frames.json: a worker's CALL" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "a worker's CALL");
    const call = adapter.replay_pipe.call_read(vector.bytes) orelse return error.TestNoCall;
    try testing.expectEqualStrings(vector.field_bytes(arena, "name"), call.name);
    try testing.expectEqual(vector.int(u64, "request_id"), call.request_id);
    const args = adapter.worker.args_read(call.args).?;
    try testing.expectEqual(vector.id("worker.id"), args.id);
    try testing.expectEqualStrings(vector.field_bytes(arena, "worker.body"), args.data);
    try testing.expectEqual(null, adapter.worker.args_read(call.args[0..17]));
}

test "frames.json: a worker's read, its rows, and a read that did not run" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "QUERY: a worker's db.query");
    var db: t.Db = .{};
    adapter.storage.write_add(&db, vector.field_bytes(arena, "query.sql"), .{
        vector.field_bytes(arena, "query.parameters[0].text"),
        @as(f64, @bitCast(try std.fmt.parseInt(
            u64,
            vector.field("query.parameters[1].float").string,
            16,
        ))),
    }, .{});
    try testing.expectEqual(1, db.count);
    const query = adapter.worker.query_write(
        &frame_buffer,
        vector.int(u64, "request_id"),
        vector.int(u16, "query.query_id"),
        try std.meta.intToEnum(wire.WorkerQueryMode, vector.int(u8, "query.mode")),
        db.writes[0].statement,
    ).?;
    try testing.expectEqualSlices(u8, vector.bytes, query);
    try testing.expectEqual(null, adapter.worker.query_write(
        frame_buffer[0 .. query.len - 1],
        1,
        0,
        .query,
        db.writes[0].statement,
    ));

    const answered = try vector_find(arena, "QUERY_RESULT: a worker's query answered");
    const Product = struct { id: []const u8, inventory: i64 };
    var rows: adapter.Rows = .{
        .bytes = adapter.worker.reply_read(answered.bytes, vector.bytes).rows,
        .pos = 0,
    };
    const product = rows.one(Product, "product").?;
    rows.end("product");
    try testing.expectEqual(null, adapter.memory.refused());
    const id = "query_result.rows[0].cells[0].text";
    try testing.expectEqualStrings(answered.field_bytes(arena, id), product.id);
    const inventory = answered.int(i64, "query_result.rows[0].cells[1].integer");
    try testing.expectEqual(inventory, product.inventory);

    const refused = try vector_find(arena, "QUERY_RESULT: a worker's query that did not run");
    try testing.expectEqualStrings(
        refused.field_bytes(arena, "query_result.text"),
        adapter.worker.reply_read(refused.bytes, vector.bytes).failed,
    );

    // The answer to another query is not this one's.
    const other = try arena.dupe(u8, vector.bytes);
    other[10] += 1;
    try testing.expect(adapter.worker.reply_read(answered.bytes, other) == .unreadable);
    try testing.expect(adapter.worker.reply_read(vector.bytes, vector.bytes) == .unreadable);
}

test "frames.json: a worker's RESULT, with an action, with none, and failed" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var frame: Frame = .{ .buffer = &frame_buffer };
    const none = try vector_find(arena, "a worker's RESULT: it named no action");
    adapter.worker.result_write(&frame, none.int(u64, "request_id"), null);
    try frame_expect(&none, &frame);

    frame = .{ .buffer = &frame_buffer };
    const action = try vector_find(arena, "a worker's RESULT: it named an action");
    adapter.worker.result_write(&frame, action.int(u64, "request_id"), .{
        .operation = action.int(u16, "worker_result.operation"),
        .id = action.id("worker_result.id"),
        .data = action.field_bytes(arena, "worker_result.data"),
    });
    try frame_expect(&action, &frame);

    for ([_]struct { []const u8, wire.FailureClass }{
        .{ "a worker's RESULT: it threw", .threw },
        .{ "a worker's RESULT: an assertion failed", .assertion },
    }) |case| {
        const name, const class = case;
        const vector = try vector_find(arena, name);
        frame = .{ .buffer = &frame_buffer };
        adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .failure);
        adapter.encode.failure(
            &frame,
            class,
            vector.field_bytes(arena, "failure.place"),
            vector.field_bytes(arena, "failure.text"),
        );
        try frame_expect(&vector, &frame);
    }
}

test "worker_result_vectors.json: every result a run can end with" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const text = try content_of(arena, "worker_result_vectors.json");
    const all = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    var written: u32 = 0;
    var refused: u32 = 0;
    for (all.array.items) |each| {
        const row = each.object;
        errdefer std.debug.print("the vector: {s}\n", .{row.get("name").?.string});
        // The vector begins at the flag, after the tag and the request.
        const payload = hex_bytes(arena, row.get("hex").?.string);
        // The reader is the one `kissly check` reads a run's end by
        // (`worker_run.zig`).
        const read = wire.parse_worker_result(payload);
        const result = (row.get("result") orelse {
            try testing.expect(row.get("refused").?.bool);
            try testing.expectEqual(null, read);
            refused += 1;
            continue;
        }).object;
        try testing.expectEqual(null, row.get("refused"));
        var frame: Frame = .{ .buffer = &frame_buffer };
        const Kind = enum { none, named, failed };
        switch (std.meta.stringToEnum(Kind, result.get("kind").?.string).?) {
            .none => {
                try testing.expect(read.? == .none);
                try testing.expectEqual(0, result.get("operation").?.integer);
                adapter.worker.result_write(&frame, 1, null);
            },
            .named => {
                const action = read.?.named;
                const id = try std.fmt.parseInt(u128, result.get("id").?.string, 16);
                try testing.expectEqual(result.get("operation").?.integer, action.operation);
                try testing.expectEqual(id, action.id);
                try testing.expectEqualStrings(result.get("data").?.string, action.data);
                adapter.worker.result_write(&frame, 1, .{
                    .operation = action.operation,
                    .id = id,
                    .data = result.get("data").?.string,
                });
            },
            .failed => {
                const failed = read.?.failed;
                const class = result.get("class").?.string;
                try testing.expectEqualStrings(class, @tagName(failed.class));
                try testing.expectEqualStrings(result.get("place").?.string, failed.place);
                try testing.expectEqualStrings(result.get("data").?.string, failed.text);
                // A failure of this adapter always says why: it has no
                // way to write one with no text.
                if (failed.text.len == 0) continue;
                adapter.encode.result_begin(&frame, 1, .failure);
                adapter.encode.failure(
                    &frame,
                    std.meta.stringToEnum(wire.FailureClass, class).?,
                    result.get("place").?.string,
                    result.get("data").?.string,
                );
            },
        }
        try testing.expectEqualSlices(u8, payload, frame.buffer[1 + 8 .. frame.used]);
        written += 1;
    }
    try testing.expect(written >= 8);
    try testing.expect(refused >= 20);
}

test "pack_name_vectors.json: what a name says of its file, and what is no name" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try document(arena_state.allocator(), "pack_name_vectors.json");
    const names = all.get("names").?.array.items;
    try testing.expect(names.len >= 4);
    for (names) |each| {
        const row = each.object;
        const name = row.get("name").?.string;
        const pack = adapter.packs.shape(name, true).?;
        try testing.expectEqualStrings(name, pack.name);
        try testing.expectEqual(row.get("public").?.bool, pack.public);
        try testing.expectEqual(row.get("size").?.integer, pack.size);
        try testing.expectEqualStrings(row.get("extension").?.string, pack.kind);
    }
    // The adapter finds no name inside a text, as the server does: a text
    // is a file's name when it is one whole, and nothing else is.
    var whole: u32 = 0;
    const texts = all.get("texts").?.array.items;
    for (texts) |each| {
        const row = each.object;
        const text = row.get("text").?.string;
        errdefer std.debug.print("the text: {s}\n", .{text});
        const found = row.get("names").?.array.items;
        const one = found.len == 1 and std.mem.eql(
            u8,
            text,
            names[@intCast(found[0].integer)].object.get("name").?.string,
        );
        try testing.expectEqual(one, adapter.packs.shape(text, true) != null);
        whole += @intFromBool(one);
    }
    try testing.expect(whole >= 1);
    try testing.expect(texts.len > whole);
}

test "frames.json: a handle's answer with every part" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const vector = try vector_find(arena, "handle_render's answer: every part");
    var db: t.Db = .{};
    adapter.storage.write_add(&db, vector.field_bytes(arena, "handle.writes[0].sql"), .{
        vector.field_bytes(arena, "handle.writes[0].parameters[0].text"),
        vector.int(i64, "handle.writes[0].parameters[1].integer"),
        @as(f64, @bitCast(try std.fmt.parseInt(
            u64,
            vector.field("handle.writes[0].parameters[2].float").string,
            16,
        ))),
        null,
        t.Blob{ .bytes = vector.field_bytes(arena, "handle.writes[0].parameters[4].blob") },
    }, .{ .rows = 1 });
    adapter.storage.write_add(&db, vector.field_bytes(arena, "handle.writes[1].sql"), .{
        vector.int(i64, "handle.writes[1].parameters[0].integer"),
        vector.field_bytes(arena, "handle.writes[1].parameters[1].text"),
    }, .{ .rows = .any });
    adapter.storage.write_add(&db, vector.field_bytes(arena, "handle.writes[2].sql"), .{
        vector.field_bytes(arena, "handle.writes[2].parameters[0].text"),
    }, .{});
    try testing.expectEqual(3, db.count);

    adapter.memory.dispatching = .handle;
    const Charge = struct { order: []const u8, amount: u32 };
    const charge = try std.json.parseFromSliceLeaky(
        Charge,
        arena,
        vector.field_bytes(arena, "handle.dispatches[0].body"),
        .{},
    );
    try testing.expectEqualStrings(
        "charge_payment",
        vector.field_bytes(arena, "handle.dispatches[0].name"),
    );
    adapter.worker.dispatch("charge_payment", vector.id("handle.dispatches[0].id"), charge);

    var page: t.Page = .{};
    page.html(vector.field_bytes(arena, "handle.items[0].bytes"), .{});
    page.run("f(n)", .{ .n = 1, .s = "</b>" });
    page.sig(.{ .count = 3, .ok = true, .label = "x" });
    for ([_]wire.ItemKind{ .append, .prepend, .before, .after, .remove }, 3..) |kind, index| {
        try testing.expectEqual(@intFromEnum(kind), vector.int(u8, try std.fmt.allocPrint(
            arena,
            "handle.items[{d}].kind",
            .{index},
        )));
        const bytes = try std.fmt.allocPrint(arena, "handle.items[{d}].bytes", .{index});
        page_write(&page, kind, vector.field_bytes(arena, bytes));
    }
    try testing.expectEqual(null, adapter.memory.refused());

    var writes: [3]adapter.encode.Write = undefined;
    for (&writes, db.writes[0..3]) |*write, made| {
        write.* = .{ .statement = made.statement.bytes(), .rows = made.rows };
    }
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
    adapter.encode.handle_answer(&frame, .{
        .status = vector.field_bytes(arena, "handle.status"),
        .session = .sign_in,
        .user = vector.id("handle.session_user"),
        .writes = &writes,
        .pieces_count = page.count,
        .pieces = adapter.memory.page[0..adapter.memory.page_used],
        .dispatches_count = adapter.memory.dispatches_count,
        .dispatches = adapter.memory.dispatches[0..adapter.memory.dispatches_used],
    });

    // The vector's code piece was written by a test's own hand, with an
    // escape of `>` that no adapter writes: the same value, in the text
    // `page.run` gives it, five bytes shorter.
    const code = vector.field_bytes(arena, "handle.items[1].bytes");
    try testing.expectEqual(1, std.mem.count(u8, code, "\\u003e"));
    const expected = try arena.alloc(u8, vector.bytes.len - 5);
    try testing.expectEqual(1, std.mem.replace(u8, vector.bytes, "\\u003e", ">", expected));
    const code_at = std.mem.indexOf(u8, expected, "{\"code\"").?;
    const size = expected[code_at - 4 ..][0..4];
    try testing.expectEqual(code.len, std.mem.readInt(u32, size, .big));
    std.mem.writeInt(u32, size, @intCast(code.len - 5), .big);
    try testing.expectEqual(null, adapter.memory.refused());
    try testing.expectEqualSlices(u8, expected, frame.buffer[0..frame.used]);
}

test "frames.json: a file as the whole answer, shown and saved under a name" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_][]const u8{
        "handle_render's answer: a file, shown",
        "handle_render's answer: a file, saved under a name",
    }, 0..) |name, index| {
        defer adapter.memory.clear();

        const vector = try vector_find(arena, name);
        const piece = vector.field_bytes(arena, "handle.items[0].bytes");
        const end = std.mem.indexOfScalar(u8, piece, '\n').?;
        var page: t.Page = .{};
        if (index == 0) {
            try testing.expectEqual(piece.len, end + 1);
            page.pack(piece[0..end], .{});
        } else {
            page.pack(piece[0..end], .{ .download = piece[end + 1 ..] });
        }
        try testing.expectEqual(null, adapter.memory.refused());
        try testing.expect(page.file);
        var frame: Frame = .{ .buffer = &frame_buffer };
        adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
        adapter.encode.handle_answer(&frame, .{
            .status = vector.field_bytes(arena, "handle.status"),
            .pieces_count = page.count,
            .pieces = adapter.memory.page[0..adapter.memory.page_used],
        });
        try frame_expect(&vector, &frame);
    }
}

test "frames.json: a handle that deletes two packed files with its write" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    const name = "handle_render's answer: a write, and two packed files deleted";
    const vector = try vector_find(arena, name);
    var db: t.Db = .{};
    adapter.storage.write_add(
        &db,
        vector.field_bytes(arena, "handle.writes[0].sql"),
        .{vector.field_bytes(arena, "handle.writes[0].parameters[0].text")},
        .{},
    );
    adapter.memory.dispatching = .handle;
    t.pack_delete(vector.field_bytes(arena, "handle.deletes[0].name"), .{});
    t.pack_delete(vector.field_bytes(arena, "handle.deletes[1].name"), .{});
    // A file named twice is deleted once.
    t.pack_delete(vector.field_bytes(arena, "handle.deletes[0].name"), .{});
    var page: t.Page = .{};
    page.html(vector.field_bytes(arena, "handle.items[0].bytes"), .{});
    try testing.expectEqual(null, adapter.memory.refused());
    var frame: Frame = .{ .buffer = &frame_buffer };
    adapter.encode.result_begin(&frame, vector.int(u64, "request_id"), .success);
    adapter.encode.handle_answer(&frame, .{
        .status = vector.field_bytes(arena, "handle.status"),
        .writes = &.{.{
            .statement = db.writes[0].statement.bytes(),
            .rows = db.writes[0].rows,
        }},
        .pieces_count = page.count,
        .pieces = adapter.memory.page[0..adapter.memory.page_used],
        .deletes_count = adapter.memory.deletes_count,
        .deletes = adapter.memory.deletes[0..adapter.memory.deletes_used],
    });
    try frame_expect(&vector, &frame);
}
