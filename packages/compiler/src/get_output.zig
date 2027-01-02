//! Lines of a generated file of a sealed build, from a place on: of the
//! project file or the manifest, as base64, which has no character that means
//! something in a page.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

const limits = @import("limits.zig");
const lines = @import("compile_lines.zig");

pub const Status = enum { ok, not_found, not_sealed };

/// `rows` is how many the whole file has.
const BuildRow = struct { sealed: bool, rows: u32 };
/// The text of `rows` rows, from the place that was asked for.
const PageRow = struct { text: []const u8, rows: u32 };

pub const Prefetch = struct { build: ?BuildRow, page: ?PageRow };
pub const Data = struct {
    name: []const u8,
    /// How many of the file's rows are before it.
    from: u32,
};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

comptime {
    // The numbers in the SQL below.
    assert(lines.manifest_first == 50);
    assert(limits.output_part_bytes == 60_000);
}

// [route] .get_output
// match GET /builds/:id/outputs/:name/:from
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const from = std.fmt.parseInt(u32, params.get("from") orelse return null, 10) catch
        return null;
    return t.Message.init(.get_output, params.get("id"), Data{
        .name = params.get("name") orelse return null,
        .from = from,
    });
}

/// The rows of one file of a build. Another name has none.
const rows_sql =
    "FROM build_lines JOIN lines ON lines.lines_hash = build_lines.lines_hash " ++
    "WHERE build_lines.build = builds.build AND CASE ?2 WHEN 'project' " ++
    "THEN lines.section < 50 WHEN 'manifest' THEN lines.section >= 50 ELSE 0 END";

// Rule 1: nothing reads a build that is not sealed.

// [prefetch] .get_output
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .build = storage.query(
            BuildRow,
            "SELECT sealed, (SELECT count(*) " ++ rows_sql ++ ") AS rows " ++
                "FROM builds WHERE id = ?1",
            .{ ctx.id, ctx.data.name },
        ),
        // As many as one page has room for: one at least, as every row has.
        .page = storage.query(
            PageRow,
            "SELECT coalesce(group_concat(text, '' ORDER BY section, place, piece), '') " ++
                "AS text, count(*) AS rows FROM (SELECT section, place, piece, text, " ++
                "sum(octet_length(text)) OVER (ORDER BY section, place, piece) AS bytes " ++
                "FROM (SELECT lines.section, lines.place, lines.piece, lines.text " ++
                "FROM builds JOIN build_lines ON build_lines.build = builds.build " ++
                "JOIN lines ON lines.lines_hash = build_lines.lines_hash " ++
                "WHERE builds.id = ?1 AND builds.sealed = 1 AND CASE ?2 WHEN 'project' " ++
                "THEN lines.section < 50 WHEN 'manifest' THEN lines.section >= 50 ELSE 0 END " ++
                "ORDER BY lines.section, lines.place, lines.piece LIMIT -1 OFFSET ?3)) " ++
                "WHERE bytes <= 60000",
            .{ ctx.id, ctx.data.name, ctx.data.from },
        ),
    };
}

// [handle] .get_output
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    const build = ctx.prefetched.build orelse return .{ .status = .not_found };
    const page = ctx.prefetched.page.?; // A sum has a row, of none too.
    if (!build.sealed) {
        // It may have lines, of the parts that are made. None is given.
        assert(page.rows == 0);
        return .{ .status = .not_sealed };
    }
    if (page.rows == 0) {
        // Another name, or a place after the last: none is left out.
        assert(ctx.data.from >= build.rows);
        return .{ .status = .not_found };
    }
    assert(ctx.data.from + page.rows <= build.rows);
    assert(page.text.len > 0);
    assert(page.text.len <= limits.output_part_bytes);
    return .{ .status = .ok };
}

// [render] .get_output
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [limits.output_text_bytes + 128]u8 = undefined;
    page.html(switch (ctx.status) {
        .ok => page_write(&buffer, &ctx) catch unreachable, // A page is at most 60,000 bytes.
        .not_found => "<p id=\"answer\">not_found</p>",
        .not_sealed => "<p id=\"answer\">not_sealed</p>",
    }, .{});
}

/// The place after these lines, which the next are asked from, and how many
/// rows the file has: as many as that, and it is whole.
fn page_write(buffer: []u8, ctx: *const Context) ![]const u8 {
    const page = &ctx.prefetched.page.?;
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    try writer.print("<p id=\"answer\">ok {d} {d}</p>\n<p id=\"text\">", .{
        ctx.data.from + page.rows, ctx.prefetched.build.?.rows,
    });
    try std.base64.standard.Encoder.encodeWriter(writer, page.text);
    try writer.writeAll("</p>");
    return stream.getWritten();
}
