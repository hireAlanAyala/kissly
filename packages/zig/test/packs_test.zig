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
        "t.pack.delete: name is \"/photos/old.pdf\"; it is a file's name as a row holds it " ++
        "(/engine-pack/...), read by this action's prefetch. For a row with no file, ask " ++
        "first: `if (row.photo) |photo| t.pack.delete(photo, .{})`");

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
