//! Packed files over the test app (`app/src/files.zig`): the files the
//! server vouches for as `ctx.packs`, a render that answers with one, and
//! the files a handle deletes, in its answer.

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;
const Reader = bytes.Reader;

const wire = protocol.wire;

const keep_file: u16 = @intFromEnum(project.Operation.keep_file);

const digits = "0123456789ab-0123456789abcdef0123456789abcdef-";
const mac = "-0123456789abcdef0123456789abcdef";
const private_pdf = "/engine-pack/v" ++ digits ++ "00000400" ++ mac ++ ".pdf";
const older_pdf = "/engine-pack/v" ++ digits ++ "00000200" ++ mac ++ ".pdf";
const public_png = "/engine-pack/p" ++ digits ++ "00000400" ++ mac ++ ".png";
const empty_pdf = "/engine-pack/v" ++ digits ++ "00000000" ++ mac ++ ".pdf";

/// A second trip of `keep_file`: its data, the names the server vouches
/// for, and the row of the file kept before.
fn call_write(
    call: *Bytes,
    body: []const u8,
    vouched: []const []const u8,
    before: ?[]const u8,
) void {
    call.context(0);
    call.int(u16, keep_file, .big);
    call.int(u128, bytes.id, .little);
    call.sized(""); // No route section.
    call.sized(""); // No parameters.
    call.sized(body);
    var section: Bytes = .{};
    for (vouched) |name| {
        section.int(u8, @intCast(name.len), .big);
        section.raw(name);
    }
    call.sized(section.slice());
    call.raw(&.{1});
    call.rows(&.{"file"}, @intFromBool(before != null));
    if (before) |name| call.cell(.{ .text = name });
}

test "packs: a file the server vouches for is in ctx.packs, and the page answers with it" {
    var call: Bytes = .{};
    const body = "{\"file\":\"" ++ private_pdf ++ "\",\"note\":\"kept.pdf\"}";
    call_write(&call, body, &.{private_pdf}, null);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try bytes.said_expect(&reader, .{ .status = "ok", .writes = 1 });
    try reader.statement_expect(
        "INSERT INTO files (id, file) VALUES (?1, ?2)",
        &.{ .{ .text = bytes.id_text }, .{ .text = private_pdf } },
    );
    try bytes.pieces_expect(&reader, &.{.{ .pack, private_pdf ++ "\nkept.pdf" }});
}

test "packs: a name the server does not vouch for is no file, and so is a public one" {
    const body = "{\"file\":\"" ++ private_pdf ++ "\",\"note\":null}";
    const public = "{\"file\":\"" ++ public_png ++ "\",\"note\":null}";
    for ([_]struct { []const u8, []const []const u8 }{
        .{ body, &.{} },
        .{ body, &.{older_pdf} },
        .{ public, &.{public_png} },
    }) |case| {
        var call: Bytes = .{};
        call_write(&call, case[0], case[1], null);
        const result = try bytes.answer("handle_render", call.slice());
        var reader: Reader = .{ .bytes = result.data };
        try bytes.said_expect(&reader, .{ .status = "not_a_file" });
        try bytes.pieces_expect(&reader, &.{.{ .signals, "{\"message\":\"Choose a PDF.\"}" }});
    }
}

test "packs: the file a handle deletes is in its answer, once" {
    var call: Bytes = .{};
    const body = "{\"file\":\"" ++ private_pdf ++ "\",\"note\":null}";
    call_write(&call, body, &.{ older_pdf, private_pdf }, older_pdf);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);

    var reader: Reader = .{ .bytes = result.data };
    try testing.expectEqualStrings("ok", reader.sized());
    try testing.expectEqual(0, reader.int(u8, .big)); // session
    try testing.expectEqual(0, reader.int(u8, .big)); // keep
    try testing.expectEqual(1, reader.int(u8, .big)); // writes
    try testing.expectEqual(@intFromEnum(wire.RowsKind.exactly), reader.int(u8, .big));
    try testing.expectEqual(1, reader.int(u32, .big));
    try reader.statement_expect(
        "UPDATE files SET file = ?2 WHERE id = ?1",
        &.{ .{ .text = bytes.id_text }, .{ .text = private_pdf } },
    );
    try testing.expectEqual(0, reader.int(u8, .big)); // dispatches
    try testing.expectEqual(1, reader.int(u8, .big)); // deletions
    try testing.expectEqualStrings(older_pdf, reader.take(reader.int(u8, .big)));
    try testing.expectEqual(1, reader.int(u8, .big)); // pieces
    try testing.expectEqual(@intFromEnum(wire.ItemKind.pack), reader.int(u8, .big));
    try testing.expectEqualStrings(private_pdf ++ "\n", reader.take(reader.int(u32, .big)));
    try reader.end_expect();
}

test "refused: what is no file's name, deleted or in the CALL, and a piece beside a file" {
    const body = "{\"file\":\"" ++ private_pdf ++ "\",\"note\":null}";
    var deleted: Bytes = .{};
    call_write(&deleted, body, &.{private_pdf}, "/photos/old.pdf");
    try bytes.failure_expect("handle_render", deleted.slice(), .threw, "[handle] .keep_file: " ++
        "t.pack_delete: name is \"/photos/old.pdf\"; it is a file's name as a row holds it " ++
        "(/engine-pack/...), read by this action's prefetch. For a row with no file, ask " ++
        "first: `if (row.photo) |photo| t.pack_delete(photo, .{})`");

    var vouched: Bytes = .{};
    call_write(&vouched, body, &.{"/engine-pack/nothing"}, null);
    try bytes.failure_expect("handle_render", vouched.slice(), .call_unreadable, "the CALL's " ++
        "packed files: \"/engine-pack/nothing\" has not the shape of a name");

    var beside: Bytes = .{};
    const empty = "{\"file\":\"" ++ empty_pdf ++ "\",\"note\":null}";
    call_write(&beside, empty, &.{empty_pdf}, null);
    try bytes.failure_expect("handle_render", beside.slice(), .threw, "[render] .keep_file: " ++
        "page.sig: this page answers with a file (page.pack), which is the whole answer");

    var download: Bytes = .{};
    const path = "{\"file\":\"" ++ private_pdf ++ "\",\"note\":\"a/b.pdf\"}";
    call_write(&download, path, &.{private_pdf}, null);
    try bytes.failure_expect("handle_render", download.slice(), .threw, "[render] .keep_file: " ++
        "page.pack: download is \"a/b.pdf\"; a file's name holds no slash and no control " ++
        "character");
}

// =====================================================================
// A worker's own files
// =====================================================================

const adapter = @import("adapter");
const forked = @import("forked.zig");
const Runner = adapter.worker.RunnerType(@import("actions").actions);
const Store = adapter.store;

const public_txt = "/engine-pack/p" ++ digits ++ "00000004" ++ mac ++ ".txt";

/// The server and the store of one run: what each answers, in turn, and
/// what each was asked.
const Outside = struct {
    rows: []const []const u8,
    store: []const Store.Answer,
    queries: Bytes = .{},
    asked: usize = 0,
    sent: [8]Store.Request = undefined,
    sent_count: usize = 0,
    texts: Bytes = .{},
    reply: Bytes = .{},

    fn ask(context: *anyopaque, query: []const u8) adapter.worker.Reply {
        const outside: *Outside = @ptrCast(@alignCast(context));
        outside.queries.raw(query[11..]);
        outside.reply = .{};
        outside.reply.raw(&.{@intFromEnum(wire.CallTag.query_result)});
        outside.reply.raw(query[1..11]);
        outside.reply.raw(&.{0});
        outside.reply.raw(outside.rows[outside.asked]);
        outside.asked += 1;
        return .{ .answer = outside.reply.slice() };
    }

    fn fetch(context: *anyopaque, request: *const Store.Request) Store.Answer {
        const outside: *Outside = @ptrCast(@alignCast(context));
        // Its texts are the run's, gone when the run has ended.
        var kept = request.*;
        inline for (.{ "address", "content_type", "body" }) |field| {
            const start = outside.texts.used;
            outside.texts.raw(@field(request, field));
            @field(kept, field) = outside.texts.buffer[start..outside.texts.used];
        }
        outside.sent[outside.sent_count] = kept;
        outside.sent_count += 1;
        return outside.store[outside.sent_count - 1];
    }
};

/// Run `shrink_file` on the private PDF.
fn shrink(outside: *Outside) !wire.WorkerResult {
    var args: Bytes = .{};
    args.int(u128, bytes.id, .little);
    args.raw("{\"file\":\"" ++ private_pdf ++ "\"}");
    const ended = try forked.run(
        Runner,
        "shrink_file",
        args.slice(),
        Outside,
        outside,
        Outside.ask,
        Outside.fetch,
    );
    const frame = wire.parse_sidecar_frame(ended.result.?) orelse return error.TestNoFrame;
    return wire.parse_worker_result(frame.payload) orelse error.TestNoResult;
}

fn answered(status: u16) Store.Answer {
    return .{ .answered = .{ .status = status, .body = "" } };
}

fn address_rows(call: *Bytes, last: []const u8, value: wire.Value) void {
    call.rows(&.{ "address", "type", last }, 1);
    call.cell(.{ .text = "http://store/file" });
    call.cell(.{ .text = "text/plain" });
    call.cell(value);
}

test "packs: a worker unpacks a file and packs one, each tried again when the store could not" {
    var kept: Bytes = .{};
    address_rows(&kept, "size", .{ .integer = 8 });
    var sent: Bytes = .{};
    address_rows(&sent, "name", .{ .text = public_txt });
    var outside: Outside = .{
        .rows = &.{ kept.slice(), sent.slice() },
        .store = &.{
            .{ .unanswered = "ConnectionRefused" },
            .{ .answered = .{ .status = 200, .body = "abcdefgh" } },
            .{ .answered = .{ .status = 503, .body = "" } },
            // It is there already, from a try whose answer was lost.
            .{ .answered = .{ .status = 412, .body = "" } },
        },
    };
    const result = try shrink(&outside);
    const named = result.named;
    try testing.expectEqual(@intFromEnum(project.Operation.file_shrunk), named.operation);
    try testing.expectEqualStrings("{\"small\":\"" ++ public_txt ++ "\"}", named.data);

    // What the server was asked: no SQL, the mode, and what it is about.
    var reader: Reader = .{ .bytes = outside.queries.slice() };
    try testing.expectEqualStrings("", reader.sized());
    try testing.expectEqual(@intFromEnum(wire.WorkerQueryMode.unpack), reader.int(u8, .big));
    try testing.expectEqual(1, reader.int(u8, .big));
    var read = wire.read_value(reader.bytes, reader.pos).?;
    try bytes.value_expect(.{ .text = private_pdf }, read.value);
    reader.pos = read.pos;
    try testing.expectEqualStrings("", reader.sized());
    try testing.expectEqual(@intFromEnum(wire.WorkerQueryMode.pack), reader.int(u8, .big));
    try testing.expectEqual(3, reader.int(u8, .big));
    for ([_]wire.Value{ .{ .integer = 4 }, .{ .text = "text/plain" }, .{ .integer = 1 } }) |value| {
        read = wire.read_value(reader.bytes, reader.pos).?;
        try bytes.value_expect(value, read.value);
        reader.pos = read.pos;
    }
    try reader.end_expect();

    // What the store was sent: each a second time, after a wait.
    try testing.expectEqual(4, outside.sent_count);
    for (outside.sent[0..4], [_]u32{ 0, 250, 0, 250 }, 0..) |request, after_ms, index| {
        try testing.expectEqual(after_ms, request.after_ms);
        try testing.expectEqualStrings("http://store/file", request.address);
        try testing.expectEqual(index >= 2, request.method == .put);
    }
    try testing.expectEqualStrings("abcd", outside.sent[3].body);
    try testing.expectEqualStrings("text/plain", outside.sent[3].content_type);
}

test "packs: a store that refuses, or never can, fails the run, and nothing more is asked" {
    var kept: Bytes = .{};
    address_rows(&kept, "size", .{ .integer = 8 });
    const down = comptime answered(500);
    for ([_]struct { []const Store.Answer, []const u8 }{
        .{ &.{answered(403)}, "t.unpack: the store answered 403" },
        .{ &.{answered(404)}, "t.unpack: the store has no such file. One that no action " ++
            "saved within an hour of its upload is deleted" },
        .{ &.{ down, down, down }, "t.unpack: the store answered 500, asked 3 times" },
        .{
            &.{ down, down, .{ .answered = .{ .status = 200, .body = "abc" } } },
            "t.unpack: the store sent 3 of its 8 bytes, asked 3 times",
        },
    }) |case| {
        var outside: Outside = .{ .rows = &.{kept.slice()}, .store = case[0] };
        const result = try shrink(&outside);
        try testing.expectEqualStrings(case[1], result.failed.text);
        try testing.expectEqual(wire.FailureClass.threw, result.failed.class);
        try testing.expectEqual(1, outside.asked);
        try testing.expectEqual(case[0].len, outside.sent_count);
    }
}

test "packs: a run out of its memory says so, and an answer with no row is refused" {
    var kept: Bytes = .{};
    address_rows(&kept, "size", .{ .integer = 8 });
    var full: Outside = .{ .rows = &.{kept.slice()}, .store = &.{.memory_full} };
    const spent = (try shrink(&full)).failed;
    try testing.expectEqualStrings("the values of one worker's run, its data, the rows of its " ++
        "queries and its files, are more than 134217728 bytes (run_size_max)", spent.text);
    try testing.expectEqual(wire.FailureClass.limit, spent.class);
    // Not tried again: a second try would have no more.
    try testing.expectEqual(1, full.sent_count);

    var none: Bytes = .{};
    none.rows(&.{ "address", "type", "size" }, 0);
    var unsaid: Outside = .{ .rows = &.{none.slice()}, .store = &.{} };
    const missing = (try shrink(&unsaid)).failed;
    try testing.expectEqualStrings("t.unpack: the server's answer has no row: where the file " ++
        "is was not said", missing.text);
    try testing.expectEqual(wire.FailureClass.call_unreadable, missing.class);
    try testing.expectEqual(0, unsaid.sent_count);
}
