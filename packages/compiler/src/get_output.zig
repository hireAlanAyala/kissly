//! A generated file of a sealed build, one part of it: the project file or
//! the manifest, as base64, which has no character that means something in a
//! page.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const limits = @import("limits.zig");

pub const Status = enum { ok, not_found, not_sealed };

const BuildRow = struct { sealed: bool, parts: u32 };
const PartRow = struct { text: []const u8 };

pub const Prefetch = struct { build: ?BuildRow, part: ?PartRow };
pub const Data = struct { name: []const u8, part: u32 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .get_output
// match GET /builds/:id/outputs/:name/:part
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const part = std.fmt.parseInt(u32, params.get("part") orelse return null, 10) catch
        return null;
    return t.Message.init(.get_output, params.get("id"), Data{
        .name = params.get("name") orelse return null,
        .part = part,
    });
}

// Rule 1: nothing reads a build that is not sealed.

// [prefetch] .get_output
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT sealed, (SELECT count(*) FROM outputs WHERE outputs.build = builds.build " ++
                "AND outputs.path = ?2) AS parts FROM builds WHERE id = ?1",
            .{ ctx.id, ctx.data.name },
        ),
        .part = storage.query(
            PartRow,
            "SELECT text FROM builds JOIN outputs ON outputs.build = builds.build " ++
                "WHERE builds.id = ?1 AND builds.sealed = 1 AND outputs.path = ?2 " ++
                "AND outputs.part = ?3",
            .{ ctx.id, ctx.data.name, ctx.data.part },
        ),
    };
}

// [handle] .get_output
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    const build = ctx.prefetched.build orelse return .{ .status = .not_found };
    if (!build.sealed) {
        // The last action of a build writes them and its seal.
        assert(build.parts == 0);
        assert(ctx.prefetched.part == null);
        return .{ .status = .not_sealed };
    }
    assert(build.parts <= limits.output_parts_max);
    const part = ctx.prefetched.part orelse {
        // Another name, or a part after the last: none is left out.
        assert(ctx.data.part >= build.parts);
        return .{ .status = .not_found };
    };
    assert(ctx.data.part < build.parts);
    assert(part.text.len > 0);
    assert(part.text.len <= limits.output_part_bytes);
    return .{ .status = .ok };
}

// [render] .get_output
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [limits.output_text_bytes + 128]u8 = undefined;
    page.html(switch (ctx.status) {
        .ok => page_write(&buffer, ctx.prefetched.build.?.parts, ctx.prefetched.part.?.text) catch
            unreachable, // A part is at most 60,000 bytes.
        .not_found => "<p id=\"answer\">not_found</p>",
        .not_sealed => "<p id=\"answer\">not_sealed</p>",
    }, .{});
}

/// How many parts the file has, and this one.
fn page_write(buffer: []u8, parts: u32, text: []const u8) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    try writer.print("<p id=\"answer\">ok {d}</p>\n<p id=\"text\">", .{parts});
    try std.base64.standard.Encoder.encodeWriter(writer, text);
    try writer.writeAll("</p>");
    return stream.getWritten();
}
